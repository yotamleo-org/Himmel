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

var (
	runnerSession   = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
	runnerData      = regexp.MustCompile(`^scripts/(?:harnesses/(?:[^/]+\.json|registry\.jq)|himmelctl/lib/(?:bypass-flags|config-keys)\.json|guardrails/guards\.json|lib/(?:policy\.mjs|policy-home\.cjs|flags\.tsv))$`)
	runnerDataDirs  = []string{"scripts/harnesses", "scripts/himmelctl/lib", "scripts/guardrails", "scripts/lib"}
	runnerToolFiles = []string{"scripts/hooks/lib/harness-tool-translate.js", "scripts/hooks/lib/harness-tool-map.json"}
)

type SessionRecord struct {
	project string
	pins    map[string]string
	data    []Identity
	checked bool
	dataErr error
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

func (s *SessionRecord) file(path string, needsPin bool) (Identity, error) {
	at := (&Checker{Project: s.project}).locate(path)
	if at.why != "" {
		return Identity{}, fmt.Errorf("%s: %s", at.rel, at.why)
	}
	body, id, err := readIdentified(at.resolved)
	if err != nil {
		return id, fmt.Errorf("%s could not be read: %w", at.rel, err)
	}
	if s.pins == nil {
		return id, nil
	}
	pin := s.pins[at.rel]
	if pin == "" && needsPin {
		return id, fmt.Errorf("%s is not in the session record", at.rel)
	}
	if pin != "" && pin != GitBlobSHA1(body) {
		return id, fmt.Errorf("%s differs from the session record", at.rel)
	}
	return id, nil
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
	id, err := s.file(filepath.Join(s.project, rel), true)
	return id.body, err
}

func (s *SessionRecord) VerifyCheck(script string) ([]Identity, error) {
	id, err := s.file(script, false)
	if err != nil {
		return nil, err
	}
	files := []Identity{id}
	if s.pins == nil {
		return files, nil
	}
	root, err := realPath(s.project)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{id.Path: true}
	for next := 0; next < len(files); next++ {
		cl := sourcedClosure(files[next].body, files[next].Path, root)
		if len(cl.Unresolved) > 0 {
			return nil, fmt.Errorf("%s has an unresolved source statement: %s", files[next].Path, cl.Unresolved[0])
		}
		for _, lib := range cl.Libs {
			resolved, err := realPath(lib)
			if err != nil {
				return nil, err
			}
			if seen[resolved] {
				continue
			}
			seen[resolved] = true
			if len(seen) > maxClosureFiles {
				return nil, fmt.Errorf("%s sources more than %d files", script, maxClosureFiles)
			}
			if id, err = s.file(lib, true); err != nil {
				return nil, err
			}
			files = append(files, id)
		}
	}
	data, err := s.guardData()
	return append(files, data...), err
}

func (s *SessionRecord) VerifyToolFiles() error {
	if s.pins == nil {
		return nil
	}
	for _, rel := range runnerToolFiles {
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

func (s *SessionRecord) guardData() ([]Identity, error) {
	if s.checked {
		return s.data, s.dataErr
	}
	s.checked = true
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
		id, err := s.file(filepath.Join(s.project, rel), true)
		if err != nil {
			s.data, s.dataErr = nil, err
			break
		}
		s.data = append(s.data, id)
	}
	return s.data, s.dataErr
}
