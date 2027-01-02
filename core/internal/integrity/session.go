package integrity

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

const recorderMaxLife = 60 * time.Second

const toolTable = "scripts/hooks/lib/harness-tool-map.json"

var (
	runnerSession   = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
	runnerData      = regexp.MustCompile(`^scripts/(?:harnesses/(?:[^/]+\.json|registry\.jq)|himmelctl/lib/(?:bypass-flags|config-keys)\.json|guardrails/guards\.json|lib/(?:policy\.mjs|policy-home\.cjs|flags\.tsv))$`)
	runnerDataDirs  = []string{"scripts/harnesses", "scripts/himmelctl/lib", "scripts/guardrails", "scripts/lib"}
	runnerToolFiles = []string{"scripts/hooks/lib/harness-tool-translate.js", toolTable}
)

type SessionRecord struct {
	project string
	pins    map[string]string
	data    []Identity
	checked bool
	dataErr error
	read    map[string]*reading
}

// reading is a file of the project as it was read and scanned in this run.
type reading struct {
	Identity
	digest  string
	code    string // the sum of its code, once asked for
	closure *Closure
	looked  map[string]bool // what the scan found to be a file, and what not
	starts  *startedFiles
}

// startedFiles is what a file starts, with what was found to be a file then.
type startedFiles struct {
	helpers []string
	looked  map[string]bool
}

func asBefore(looked map[string]bool) bool {
	for path, was := range looked {
		if isFile(path) != was {
			return false
		}
	}
	return true
}

// settled is the age from which a later edit surely has another change time.
const settled = time.Second

// open gives a file as it is now. It is read again only when it has changed.
func (s *SessionRecord) open(path string) (*reading, error) {
	if r := s.read[path]; r != nil {
		if _, same := Unchanged([]Identity{r.Identity}); same {
			return r, nil
		}
		delete(s.read, path)
	}
	start := time.Now()
	body, id, err := readIdentified(path)
	if err != nil {
		return nil, err
	}
	r := &reading{Identity: id, digest: GitBlobSHA1(body)}
	if start.Sub(time.Unix(0, id.ctime)) > settled {
		if s.read == nil {
			s.read = map[string]*reading{}
		}
		s.read[path] = r
	}
	return r, nil
}

func (r *reading) sources(root string) Closure {
	if r.closure != nil && asBefore(r.looked) {
		return *r.closure
	}
	r.looked = map[string]bool{}
	cl := sourcedClosure(r.body, r.Path, root, func(path string) bool {
		r.looked[path] = isFile(path)
		return r.looked[path]
	})
	r.closure = &cl
	return cl
}

func (r *reading) helpers(root string, pins map[string]string) []string {
	if r.starts == nil || !asBefore(r.starts.looked) {
		looked := map[string]bool{}
		r.starts = &startedFiles{looked: looked, helpers: siblingHelpers(r.body, r.Path, root, pins, func(path string) bool {
			looked[path] = isFile(path)
			return looked[path]
		})}
	}
	return r.starts.helpers
}

func OpenSessionRecord(dir, project, session string) (*SessionRecord, error) {
	s := &SessionRecord{project: project}
	if !runnerSession.MatchString(session) {
		return s, nil
	}
	path := filepath.Join(dir, session)
	if s.pins = readPins(path + ".json"); s.pins != nil {
		return s, nil
	}
	if _, err := os.Stat(path + ".json.lock"); err == nil {
		entries, _ := os.ReadDir(dir)
		if slices.ContainsFunc(entries, func(e os.DirEntry) bool { return strings.HasPrefix(e.Name(), session+".json.old-") }) {
			return nil, errors.New("the session record is being published")
		}
	}
	marker, err := os.ReadFile(path + ".recorder") //nolint:gosec // G304: a file name made of the checked session id.
	state := strings.TrimSpace(string(marker))
	if err == nil && state != "done" && state != "failed" {
		if st, statErr := os.Stat(path + ".recorder"); statErr == nil && time.Since(st.ModTime()) > recorderMaxLife {
			state = "failed"
		}
	}
	if s.pins = readPins(path + ".json"); s.pins != nil {
		return s, nil
	}
	switch state {
	case "done":
		return nil, fmt.Errorf("the session record %s.json is missing or unreadable", path)
	case "failed":
		if _, err := os.Stat(path + ".recorder-notified"); err != nil {
			return nil, errors.New("the session has no record and was not told so yet")
		}
	}
	return s, nil
}

func readPins(path string) map[string]string {
	raw, err := os.ReadFile(path) //nolint:gosec // G304: a file name made of the checked session id.
	if err != nil {
		return nil
	}
	var record struct {
		Pins map[string]any `json:"pins"`
	}
	if json.Unmarshal(raw, &record) != nil || record.Pins == nil {
		return nil
	}
	pins := make(map[string]string, len(record.Pins))
	for rel, digest := range record.Pins {
		pins[rel], _ = digest.(string)
	}
	return pins
}

func (s *SessionRecord) file(path string, needsPin bool) (*reading, error) {
	at := (&Checker{Project: s.project}).locate(path)
	if at.why != "" {
		return nil, fmt.Errorf("%s: %s", at.rel, at.why)
	}
	r, err := s.open(at.resolved)
	if err != nil {
		return nil, fmt.Errorf("%s could not be read: %w", at.rel, err)
	}
	if s.pins == nil {
		return r, nil
	}
	pin := s.pins[at.rel]
	if pin == "" && needsPin {
		return nil, fmt.Errorf("%s is not in the session record", at.rel)
	}
	if pin != "" && pin != r.digest {
		return nil, fmt.Errorf("%s differs from the session record", at.rel)
	}
	return r, nil
}

// SameCode compares the sum that codeSum makes of a project file, for a file
// whose bytes are others than the compared ones.
func (s *SessionRecord) SameCode(rel, want string, codeSum func([]byte) (string, error)) (Identity, bool) {
	r, err := s.file(filepath.Join(s.project, rel), false)
	if err != nil || want == "" {
		return Identity{}, false
	}
	if r.code == "" {
		if r.code, err = codeSum(r.body); err != nil {
			r.code = "none"
		}
	}
	return r.Identity, r.code == want
}

// Same reports whether a project file has these bytes, by the sum that the
// comparison with the session record computes.
func (s *SessionRecord) Same(rel, blob string) (Identity, bool) {
	r, err := s.file(filepath.Join(s.project, rel), false)
	if err != nil || r.digest != blob {
		return Identity{}, false
	}
	return r.Identity, true
}

func (s *SessionRecord) Holds(rel string) bool {
	return s.pins[rel] != ""
}

// ReadRecorded returns the bytes of a project file that the session record
// must vouch for.
func (s *SessionRecord) ReadRecorded(rel string) ([]byte, error) {
	if s.pins == nil {
		return nil, fmt.Errorf("the session has no record to compare %s with", rel)
	}
	r, err := s.file(filepath.Join(s.project, rel), true)
	if err != nil {
		return nil, err
	}
	return r.body, nil
}

// VerifyCheck holds a check, what it sources and what it starts to the session
// record, as today's runner does before it starts the check.
func (s *SessionRecord) VerifyCheck(script string) ([]Identity, error) {
	member, err := s.file(script, false)
	if err != nil {
		return nil, err
	}
	files := []Identity{member.Identity}
	if s.pins == nil {
		return files, nil
	}
	root, err := realPath(s.project)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{member.Path: true}
	add := func(path string) (*reading, error) {
		resolved, err := realPath(path)
		if err != nil || seen[resolved] {
			return nil, err
		}
		seen[resolved] = true
		if len(seen) > maxClosureFiles {
			return nil, fmt.Errorf("%s reaches more than %d files", script, maxClosureFiles)
		}
		found, err := s.file(path, true)
		if err != nil {
			return nil, err
		}
		files = append(files, found.Identity)
		return found, nil
	}
	queue := []*reading{member}
	var started []string
	for len(queue) > 0 {
		from := queue[0]
		queue = queue[1:]
		cl := from.sources(root)
		if line, ok := cl.undecided(); ok {
			return nil, fmt.Errorf("%s has an unresolved source statement: %s", from.Path, line)
		}
		for _, lib := range cl.Libs {
			found, err := add(lib)
			if err != nil {
				return nil, err
			}
			if found != nil {
				queue = append(queue, found)
			}
		}
		started = append(started, from.helpers(root, s.pins)...)
	}
	for len(started) > 0 {
		found, err := add(started[0])
		if err != nil {
			return nil, err
		}
		started = started[1:]
		if found == nil {
			continue
		}
		if ext := filepath.Ext(found.Path); ext == ".sh" || ext == "" {
			started = append(started, found.sources(root).Libs...)
			started = append(started, found.helpers(root, s.pins)...)
		}
	}
	data, err := s.guardData()
	return append(files, data...), err
}

func (s *SessionRecord) VerifyToolFiles() error {
	return s.VerifyPresent(runnerToolFiles...)
}

// VerifyPresent checks files that a run may read. A record, where there is one,
// must vouch for each that is there or that it names.
func (s *SessionRecord) VerifyPresent(rels ...string) error {
	if s.pins == nil {
		return nil
	}
	for _, rel := range rels {
		path := filepath.Join(s.project, rel)
		if s.pins[rel] == "" && !isFile(path) {
			continue
		}
		if _, err := s.file(path, true); err != nil {
			return err
		}
	}
	return nil
}

// ToolTable returns the checkout's table of tool names, the one today's runner
// translates with. A record, where there is one, must vouch for it.
func (s *SessionRecord) ToolTable() ([]byte, error) {
	r, err := s.file(filepath.Join(s.project, toolTable), true)
	if err != nil {
		return nil, err
	}
	return r.body, nil
}

func (s *SessionRecord) guardData() ([]Identity, error) {
	if s.checked && s.dataErr == nil {
		if _, same := Unchanged(s.data); same {
			return s.data, s.dataErr
		}
	}
	s.checked, s.data, s.dataErr = true, nil, nil
	var rels []string
	for rel := range s.pins {
		if runnerData.MatchString(rel) {
			rels = append(rels, rel)
		}
	}
	for _, dir := range runnerDataDirs {
		entries, _ := os.ReadDir(filepath.Join(s.project, dir))
		for _, e := range entries {
			if rel := dir + "/" + e.Name(); runnerData.MatchString(rel) {
				rels = append(rels, rel)
			}
		}
	}
	slices.Sort(rels)
	for _, rel := range slices.Compact(rels) {
		r, err := s.file(filepath.Join(s.project, rel), true)
		if err != nil {
			s.data, s.dataErr = nil, err
			break
		}
		s.data = append(s.data, r.Identity)
	}
	return s.data, s.dataErr
}
