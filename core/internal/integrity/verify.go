package integrity

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
)

// Reason prefixes, as hook-integrity.js spells them; the class of a deny is
// read from its prefix.
const (
	sourcedDeny   = "sourced-lib: "
	escapesDeny   = "escapes-project: "
	outsideDeny   = "outside-project: "
	unwalkable    = "unwalkable: "
	missingRecord = "missing-record: "
	neverBypass   = "never-bypass: "
	offAnchorTip  = "not the anchor tip"
	pinOffLine    = "pinned blob is not on the anchor line"
)

// Identity holds verified bytes and an inode, ctime and size heuristic.
// Edits within one filesystem clock tick can escape the metadata check.
type Identity struct {
	Path  string
	info  os.FileInfo
	ctime int64
	body  []byte
}

type Verdict struct {
	OK      bool
	RelPath string
	Reason  string
	Files   []Identity
}

func deny(rel, reason string) Verdict {
	return Verdict{RelPath: rel, Reason: reason}
}

func normalize(p string) string {
	return strings.TrimRight(strings.ReplaceAll(p, `\`, "/"), "/")
}

func absolute(p string) string {
	if a, err := filepath.Abs(p); err == nil {
		return a
	}
	return p
}

func realPath(p string) (string, error) {
	return filepath.EvalSymlinks(absolute(p))
}

// under reports whether p is strictly inside root and returns the relative
// path with exact case.
func under(p, root string) (string, bool) {
	p, root = normalize(p), normalize(root)+"/"
	if len(p) <= len(root) {
		return "", false
	}
	head := p[:len(root)]
	if head != root {
		return "", false
	}
	return p[len(root):], true
}

type place struct {
	rel      string
	resolved string
	why      string
}

// locate resolves script against the project. A path that resolves outside
// the project, or that reaches its file through any link below the project
// root, is refused: only one relative path may name a pinned file.
func (c *Checker) locate(script string) place {
	spelled := absolute(script)
	realRoot, err := realPath(c.Project)
	if err != nil {
		return place{rel: normalize(script), why: unwalkable + "the project directory could not be resolved"}
	}
	lexRel, lexIn := under(spelled, absolute(c.Project))
	if !lexIn {
		lexRel, lexIn = under(spelled, realRoot)
	}
	resolved, err := realPath(script)
	if err != nil {
		rel := lexRel
		if !lexIn {
			rel = normalize(script)
		}
		return place{rel: rel, why: unwalkable + "a missing file, a symlink loop, or a dangling or unreadable link"}
	}
	realRel, realIn := under(resolved, realRoot)
	switch {
	case !lexIn && !realIn:
		return place{rel: normalize(script), why: outsideDeny + "it lies outside the project"}
	case !realIn:
		return place{rel: lexRel, why: fmt.Sprintf("%sresolves to %s, outside the project", escapesDeny, normalize(resolved))}
	case realRel != lexRel:
		return place{rel: realRel, why: fmt.Sprintf("%sit is reached through a link (%s), so its pin is ambiguous", unwalkable, lexRel)}
	}
	return place{rel: realRel, resolved: resolved}
}

func readIdentified(path string) ([]byte, Identity, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0) //nolint:gosec // G304: locate checked containment and links before this no-follow open.
	if err != nil {
		return nil, Identity{}, err
	}
	defer func() { _ = f.Close() }()
	before, err := f.Stat()
	if err != nil {
		return nil, Identity{}, err
	}
	if !before.Mode().IsRegular() {
		return nil, Identity{}, errors.New("not a regular file")
	}
	body, err := io.ReadAll(io.LimitReader(f, (8<<20)+1))
	if err != nil {
		return nil, Identity{}, err
	}
	after, err := f.Stat()
	if err != nil {
		return nil, Identity{}, err
	}
	c1, ok1 := ChangeTime(before)
	c2, ok2 := ChangeTime(after)
	if !ok1 || !ok2 || c1 != c2 || after.Size() != int64(len(body)) {
		return nil, Identity{}, errors.New("it changed while it was read")
	}
	return body, Identity{Path: path, info: after, ctime: c2, body: body}, nil
}

// Unchanged reports the first change in file identity or metadata.
func Unchanged(files []Identity) (string, bool) {
	for _, id := range files {
		fi, err := os.Lstat(id.Path)
		if err != nil || !os.SameFile(fi, id.info) {
			return id.Path, false
		}
		if ct, ok := ChangeTime(fi); !ok || ct != id.ctime || fi.Size() != id.info.Size() {
			return id.Path, false
		}
	}
	return "", true
}

// verifyFile checks one file against the session pins and returns the bytes
// it checked. A file with no pin is adopted only when its bytes are on the
// anchor line.
func (c *Checker) verifyFile(script string) (Verdict, []byte) {
	if c.Project == "" {
		return deny(normalize(script), missingRecord+"no project to check against"), nil
	}
	at := c.locate(script)
	if at.why != "" {
		return deny(at.rel, at.why), nil
	}
	r, err := c.current()
	if err != nil || r == nil {
		return deny(at.rel, missingRecord+c.RecordPath()), nil
	}
	body, id, err := readIdentified(at.resolved)
	if err != nil {
		return deny(at.rel, unwalkable+"it could not be read ("+err.Error()+")"), nil
	}
	actual := GitBlobSHA1(body)
	if r.Release {
		actual = sha256sum(body)
	}
	ok := Verdict{OK: true, RelPath: at.rel, Files: []Identity{id}}
	switch expected := r.Pins[at.rel]; expected {
	case actual:
		return ok, body
	case "":
		if r.Release || pinned(at.rel) {
			return deny(at.rel, missingRecord+"no pin for "+at.rel), nil
		}
		c.forget()
		if v := c.adoptUnpinned(r, at.rel, actual); !v.OK {
			return v, nil
		}
		return ok, body
	}
	c.forget()
	if v := c.resolveMismatch(r, at.rel, actual); !v.OK {
		return v, nil
	}
	return ok, body
}

const maxClosureFiles = 256

func (c *Checker) verifyUnbypassed(script string) Verdict {
	member, body := c.verifyFile(script)
	if !member.OK {
		return member
	}
	root, err := realPath(c.Project)
	if err != nil {
		return deny(member.RelPath, unwalkable+"the project directory could not be resolved")
	}
	r, err := c.current()
	if err != nil || r == nil {
		return deny(member.RelPath, missingRecord+c.RecordPath())
	}
	files := member.Files
	seen := map[string]bool{files[0].Path: true}
	type pending struct {
		path string
		body []byte
		rel  string
	}
	// The member and what it sources are held to the runner's rule and are
	// drained first. Executed helpers, and what they reach, are gathered for
	// the snapshot only: the runner never judges their source statements.
	queue := []pending{{files[0].Path, body, member.RelPath}}
	var executed []string
	var failed *Verdict
	add := func(lib string) (pending, bool) {
		key := filepath.Clean(lib)
		if failed != nil || seen[key] {
			return pending{}, false
		}
		seen[key] = true
		if len(seen) > maxClosureFiles {
			v := deny(normalize(lib), fmt.Sprintf("%sthe closure exceeds %d files", sourcedDeny, maxClosureFiles))
			failed = &v
			return pending{}, false
		}
		v, libBody := c.verifyFile(lib)
		if !v.OK {
			if !strings.HasPrefix(v.Reason, missingRecord) && !strings.HasPrefix(v.Reason, sourcedDeny) {
				v.Reason = sourcedDeny + v.Reason
			}
			failed = &v
			return pending{}, false
		}
		files = append(files, v.Files...)
		ext := filepath.Ext(lib)
		return pending{v.Files[0].Path, libBody, v.RelPath}, ext == ".sh" || ext == ""
	}
	for failed == nil && len(queue) > 0 {
		next := queue[0]
		queue = queue[1:]
		cl := sourcedClosure(next.body, next.path, root, isFile)
		if line, ok := cl.undecided(); ok {
			return deny(next.rel, sourcedDeny+"unresolved source statement `"+line+"`")
		}
		for _, lib := range cl.Libs {
			if found, walk := add(lib); walk {
				queue = append(queue, found)
			}
		}
		executed = append(executed, siblingHelpers(next.body, next.path, root, r.Pins, isFile)...)
	}
	for failed == nil && len(executed) > 0 {
		found, walk := add(executed[0])
		executed = executed[1:]
		if walk {
			executed = append(executed, sourcedClosure(found.body, found.path, root, isFile).Libs...)
			executed = append(executed, siblingHelpers(found.body, found.path, root, r.Pins, isFile)...)
		}
	}
	if failed != nil {
		return *failed
	}
	data := c.VerifyGuardData()
	if !data.OK {
		return data
	}
	return Verdict{OK: true, RelPath: member.RelPath, Files: append(files, data.Files...)}
}

var neverBypassHooks = []string{"scripts/hooks/guard-t3-thread-tools.sh"}

// This label changes the diagnostic only. No guard can bypass verification.
func (c *Checker) IsNeverBypassHook(script string) bool {
	return slices.ContainsFunc(neverBypassHooks, func(rel string) bool { return c.IsProjectMember(script, rel) })
}

// IsProjectMember reports whether script is the project's rel, both as spelled
// and as resolved.
func (c *Checker) IsProjectMember(script, rel string) bool {
	if c.Project == "" || script == "" {
		return false
	}
	lex, ok := under(absolute(script), absolute(c.Project))
	if !ok || lex != rel {
		return false
	}
	root, err1 := realPath(c.Project)
	resolved, err2 := realPath(script)
	if err1 != nil || err2 != nil {
		return false
	}
	got, ok := under(resolved, root)
	return ok && got == rel
}

// Native translation and runner code are covered by the core digest.
// No JavaScript runner library is loaded.
func (c *Checker) VerifyMember(script string) Verdict {
	v := c.verifyUnbypassed(script)
	if !v.OK && c.IsNeverBypassHook(script) && IsPinDrift(v.Reason) {
		v.Reason = neverBypass + v.Reason
	}
	return v
}

func (c *Checker) ReadVerified(path string) ([]byte, Verdict) {
	v, body := c.verifyFile(path)
	return body, v
}

var (
	guardData     = regexp.MustCompile(`^scripts/(?:chokepoints\.json|hooks/lib/[^/]+\.jq|harnesses/(?:[^/]+\.json|registry\.jq)|himmelctl/lib/(?:bypass-flags|config-keys)\.json|guardrails/guards\.json|lib/(?:policy\.mjs|policy-home\.cjs|flags\.tsv))$|^registry/[^/]+\.json$`)
	guardDataDirs = []string{"scripts", "scripts/hooks/lib", "scripts/harnesses", "scripts/himmelctl/lib", "scripts/guardrails", "scripts/lib", "registry"}
)

// VerifyGuardData checks every guard data file that is pinned or present,
// the compiled index under registry/ included, once per checker.
func (c *Checker) VerifyGuardData() Verdict {
	if c.guardData != nil {
		return *c.guardData
	}
	r, err := c.current()
	if err != nil || r == nil {
		return deny("", missingRecord+c.RecordPath())
	}
	rels := map[string]bool{}
	for rel := range r.Pins {
		if guardData.MatchString(rel) {
			rels[rel] = true
		}
	}
	for _, dir := range guardDataDirs {
		entries, err := os.ReadDir(filepath.Join(c.Project, dir))
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			v := deny(dir, unwalkable+"the guard data directory could not be listed")
			return v
		}
		for _, e := range entries {
			if rel := dir + "/" + e.Name(); guardData.MatchString(rel) {
				rels[rel] = true
			}
		}
	}
	sorted := slices.Sorted(func(yield func(string) bool) {
		for rel := range rels {
			if !yield(rel) {
				return
			}
		}
	})
	v := Verdict{OK: true}
	for _, rel := range sorted {
		one, _ := c.verifyFile(filepath.Join(c.Project, rel))
		if !one.OK {
			v = one
			break
		}
		v.Files = append(v.Files, one.Files...)
	}
	c.guardData = &v
	return v
}

var denyClass = []string{missingRecord, escapesDeny, outsideDeny, unwalkable}

func IsPinDrift(reason string) bool {
	for _, p := range denyClass {
		if strings.HasPrefix(reason, p) {
			return false
		}
	}
	return true
}

var (
	confirmedChange = []string{offAnchorTip, pinOffLine}
	plainName       = regexp.MustCompile(`^[\w./@+-]+$`)
)

const EveryCall = "every call"

func ClosingLine(v Verdict, refused string) string {
	reason := strings.TrimPrefix(strings.TrimPrefix(v.Reason, neverBypass), sourcedDeny)
	if !slices.Contains(confirmedChange, reason) || !plainName.MatchString(v.RelPath) ||
		refused != EveryCall && !plainName.MatchString(refused) {
		return ""
	}
	return fmt.Sprintf(" Try the same call once more. If it is refused again, end your turn with exactly this line, so that whoever gave you the work sees it: BLOCKED hook-integrity: %s changed, %s refused", v.RelPath, refused)
}

func Message(script string, v Verdict) string {
	name := filepath.Base(script)
	reason, never := strings.CutPrefix(v.Reason, neverBypass)
	hint := "The core honors no integrity bypass; the edit takes effect for new sessions after it merges."
	if never {
		hint = neverBypass + "this hook is never bypassed; its edit takes effect for new sessions after it merges."
	}
	switch {
	case strings.HasPrefix(reason, missingRecord):
		return fmt.Sprintf("himmel: DENY %s — the session's integrity record is missing or unreadable (%s), so nothing vouches for %s. Start a new session to record a fresh one.", name, strings.TrimPrefix(reason, missingRecord), v.RelPath)
	case strings.HasPrefix(reason, escapesDeny):
		return fmt.Sprintf("himmel: DENY %s — the hook path is spelled inside the project (%s) but %s, so no session pin can vouch for it.", name, v.RelPath, strings.TrimPrefix(reason, escapesDeny))
	case strings.HasPrefix(reason, outsideDeny):
		return fmt.Sprintf("himmel: DENY %s — %s (%s); the core runs only project files a session pin vouches for.", name, strings.TrimPrefix(reason, outsideDeny), v.RelPath)
	case strings.HasPrefix(reason, sourcedDeny):
		return fmt.Sprintf("himmel: DENY %s — a file it sources or executes (%s) cannot be vouched for: %s. %s", name, v.RelPath, strings.TrimPrefix(reason, sourcedDeny), hint)
	case strings.HasPrefix(reason, unwalkable):
		return fmt.Sprintf("himmel: DENY %s — the hook path (%s) could not be walked (%s), so which pins bind it is unknown.", name, v.RelPath, strings.TrimPrefix(reason, unwalkable))
	}
	msg := fmt.Sprintf("himmel: DENY %s — on-disk content no longer matches the git-committed version pinned at session start (%s). A guard that fails this check cannot be trusted to run tampered, so the tool call it would have evaluated is refused instead. ", name, v.RelPath)
	if reason != "" {
		msg += "Re-pin refused: " + reason + ". "
	}
	return msg + hint
}
