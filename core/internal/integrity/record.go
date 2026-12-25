// Package integrity pins the runtime and verifies guard dependencies for one session.
package integrity

import (
	"context"
	"crypto/sha1" //nolint:gosec // G505: git's blob id is SHA-1; this matches it, it does not choose it.
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"himmel/core/internal/safefs"
)

type Record struct {
	Pins      map[string]string `json:"pins"`
	AnchorRef string            `json:"anchor_ref,omitempty"`
	Anchor    string            `json:"anchor,omitempty"`
	GitDir    string            `json:"git_dir,omitempty"`
	Project   string            `json:"project"`
	Release   bool              `json:"release,omitempty"`
	Core      string            `json:"core_sha256"`
	Launcher  string            `json:"launcher_sha256"`
	Failure   string            `json:"failure,omitempty"`
}

func (r *Record) v2() bool {
	return r != nil && r.AnchorRef != "" && r.Anchor != "" && r.GitDir != ""
}

var safeSession = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)

func DefaultDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".himmel", "state", "integrity"), nil
}

func GitBlobSHA1(b []byte) string {
	h := sha1.New() //nolint:gosec // G401: see the import.
	_, _ = fmt.Fprintf(h, "blob %d\x00", len(b))
	_, _ = h.Write(b)
	return hex.EncodeToString(h.Sum(nil))
}

func FileSHA256(path string) (string, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0) //nolint:gosec // G304: the core's own executable or the launcher the CLI named.
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	if st, e := f.Stat(); e != nil || !st.Mode().IsRegular() {
		return "", errors.New("binary is not a regular file")
	}
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

type Checker struct {
	Dir     string
	Project string
	Session string
	Release bool
	// Deadline bounds every git call; zero means gitBudget per call.
	Deadline time.Time
	// Channel is the update channel whose newest local release tag may vouch
	// for bytes that differ from the anchor tip: "stable", "pre" or empty.
	Channel string

	record    *Record
	fixed     bool
	guardData *Verdict
}

func (c *Checker) RecordPath() string {
	if !safeSession.MatchString(c.Session) {
		return ""
	}
	return filepath.Join(c.Dir, c.Session+".json")
}

func (c *Checker) failurePath() string {
	return strings.TrimSuffix(c.RecordPath(), ".json") + ".failure"
}

func (c *Checker) realProject() (string, error) {
	return realPath(c.Project)
}

func (c *Checker) load() (*Record, error) {
	path := c.RecordPath()
	if path == "" {
		return nil, fmt.Errorf("unsafe session id %q", c.Session)
	}
	raw, err := safefs.ReadFile(c.Dir, filepath.Base(path))
	if safefs.Missing(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var r Record
	if err := json.Unmarshal(raw, &r); err != nil {
		return nil, fmt.Errorf("unreadable record %s", path)
	}
	if r.Release != c.Release || len(r.Pins) == 0 || r.Project == "" || r.Core == "" || r.Launcher == "" {
		return nil, fmt.Errorf("incomplete record %s", path)
	}
	size := sha1.Size
	if r.Release {
		size = sha256.Size
	}
	for rel, digest := range r.Pins {
		sum, err := hex.DecodeString(digest)
		if err != nil || len(sum) != size || !filepath.IsLocal(rel) || filepath.Clean(rel) != rel {
			return nil, fmt.Errorf("invalid pin for %q", rel)
		}
	}
	if root, err := c.realProject(); err != nil || root != r.Project {
		return nil, fmt.Errorf("record %s belongs to %s, not this project", path, r.Project)
	}
	return &r, nil
}

func (c *Checker) current() (*Record, error) {
	if c.record != nil {
		return c.record, nil
	}
	r, err := c.load()
	c.record = r
	return r, err
}

func AtHead(project, session string) (*Checker, error) {
	c := &Checker{Project: project, Session: session, fixed: true}
	pins, err := c.pinsAtHead()
	if err != nil {
		return nil, err
	}
	c.record = &Record{Pins: pins, Project: project}
	return c, nil
}

func (c *Checker) forget() {
	if c.fixed {
		return
	}
	c.record = nil
	c.guardData = nil
}

func (c *Checker) persist(r *Record) error {
	path := c.RecordPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	body, err := json.Marshal(r)
	if err != nil {
		return err
	}
	if err := safefs.Publish(path, append(body, '\n'), 0o400); err != nil {
		return err
	}
	c.record = r
	return nil
}

const (
	lockWait = 200 * time.Millisecond
	lockPoll = 10 * time.Millisecond

	gitBudget = 5 * time.Second
)

// An open descriptor owns the lock. The kernel releases it on process death.
// Never unlink the inode while another writer could be waiting on it.
func (c *Checker) lock() (func(), error) {
	if err := os.MkdirAll(c.Dir, 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(c.RecordPath()+".lock", os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0o600)
	if err != nil {
		return nil, err
	}
	until := time.Now().Add(lockWait)
	if !c.Deadline.IsZero() && c.Deadline.Before(until) {
		until = c.Deadline
	}
	for {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { _ = f.Close() }, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) || time.Now().After(until) {
			_ = f.Close()
			return nil, fmt.Errorf("could not take the record lock: %w", err)
		}
		time.Sleep(lockPoll)
	}
}

func (c *Checker) git(args ...string) (string, bool, error) {
	budget := gitBudget
	if !c.Deadline.IsZero() {
		budget = min(budget, time.Until(c.Deadline))
	}
	if budget <= 0 {
		return "", false, errors.New("the entry deadline passed before git could run")
	}
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", args...) //nolint:gosec // G204: fixed git subcommands and separate non-shell arguments.
	cmd.Env = append(scrubbedEnv(), "GIT_NO_REPLACE_OBJECTS=1", "GIT_TERMINAL_PROMPT=0", "LC_ALL=C")
	cmd.Dir = os.TempDir()
	cmd.WaitDelay = 100 * time.Millisecond
	out, err := cmd.Output()
	if ctx.Err() != nil {
		return "", false, fmt.Errorf("git exceeded the %s verification budget", budget)
	}
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		return "", false, errors.New("git is unavailable")
	}
	return strings.TrimSpace(string(out)), err == nil, nil
}

var gitRedirects = map[string]bool{
	"GIT_DIR": true, "GIT_WORK_TREE": true, "GIT_COMMON_DIR": true, "GIT_INDEX_FILE": true, "GIT_OBJECT_DIRECTORY": true,
	"GIT_ALTERNATE_OBJECT_DIRECTORIES": true, "GIT_PREFIX": true, "GIT_IMPLICIT_WORK_TREE": true, "GIT_GRAFT_FILE": true,
	"GIT_REPLACE_REF_BASE": true, "GIT_SHALLOW_FILE": true, "GIT_CONFIG": true, "GIT_CONFIG_PARAMETERS": true, "GIT_CONFIG_COUNT": true,
}

func scrubbedEnv() []string {
	var out []string
	for _, kv := range os.Environ() {
		if name, _, _ := strings.Cut(kv, "="); !gitRedirects[name] {
			out = append(out, kv)
		}
	}
	return out
}

func (c *Checker) inRecorded(r *Record, args ...string) (string, bool, error) {
	return c.git(append([]string{"--git-dir=" + r.GitDir}, args...)...)
}

// Include the runtime's executed helpers alongside its guards and data.
var pinnedDirs = []string{
	"scripts/chokepoints.json", "scripts/hooks", "scripts/guardrails", "scripts/lib", "scripts/handover", "scripts/lanes/lib",
	"marketplace/plugins/himmel-ops/hooks", "marketplace/plugins/himmel-bus/lib", "scripts/harnesses",
	"scripts/himmelctl/lib", "scripts/himmel", "registry", "scripts/context-fill.sh", "scripts/qmd/vocab-expand.py",
}

var (
	pinDataDirs = regexp.MustCompile(`^scripts/(harnesses|himmelctl)/`)
	pinData     = regexp.MustCompile(`^scripts/(harnesses/([^/]+\.json|registry\.jq)|himmelctl/lib/(bypass-flags|config-keys)\.json)$`)
	pinOther    = regexp.MustCompile(`^scripts/(chokepoints\.json|hooks/lib/[^/]+\.jq|guardrails/guards\.json|lib/(flags\.tsv|test-run-guard))$|\.(sh|[cm]?js|py)$|^scripts/hooks/lib/harness-tool-map\.json$|^scripts/himmel/|^registry/`)
)

func pinned(rel string) bool {
	if pinDataDirs.MatchString(rel) {
		return pinData.MatchString(rel)
	}
	for _, dir := range pinnedDirs {
		if rel == dir || strings.HasPrefix(rel, dir+"/") {
			return pinOther.MatchString(rel)
		}
	}
	return false
}

func (c *Checker) pinsAtHead() (map[string]string, error) {
	args := append([]string{"-C", c.Project, "ls-tree", "-r", "-z", "HEAD", "--"}, pinnedDirs...)
	out, ok, err := c.git(args...)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, errors.New("git ls-tree could not list the pinned set at HEAD")
	}
	pins := map[string]string{}
	for entry := range strings.SplitSeq(out, "\x00") {
		meta, rel, found := strings.Cut(entry, "\t")
		fields := strings.Fields(meta)
		if !found || len(fields) != 3 || fields[1] != "blob" || rel == "" || !pinned(rel) {
			continue
		}
		pins[rel] = fields[2]
	}
	if len(pins) == 0 {
		return nil, errors.New("the pinned set at HEAD is empty")
	}
	return pins, nil
}

func (c *Checker) defaultBranch() string {
	if ref, ok, _ := c.git("-C", c.Project, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"); ok && ref != "" {
		if b := strings.TrimPrefix(ref, "origin/"); b != "" {
			return b
		}
	}
	for _, b := range []string{"main", "master"} {
		if _, ok, _ := c.git("-C", c.Project, "rev-parse", "--verify", "--quiet", "refs/heads/"+b); ok {
			return b
		}
	}
	if b, ok, _ := c.git("-C", c.Project, "config", "init.defaultBranch"); ok && b != "" {
		return b
	}
	return "main"
}

// The first event establishes pins. Later changes require the anchor check.
func (c *Checker) Pin(corePath, launcherPath string) (*Record, error) {
	if c.RecordPath() == "" {
		return nil, fmt.Errorf("unsafe session id %q", c.Session)
	}
	if corePath == "" || launcherPath == "" {
		return nil, errors.New("the core and the launcher must both be known to pin a session")
	}
	if r, err := c.current(); r != nil || err != nil {
		return r, err
	}
	unlock, err := c.lock()
	if err != nil {
		return nil, err
	}
	defer unlock()
	if r, loadErr := c.load(); r != nil || loadErr != nil {
		c.record = r
		return r, loadErr
	}
	marker := c.RecordPath() + ".started"
	if _, lstatErr := os.Lstat(marker); !errors.Is(lstatErr, os.ErrNotExist) {
		return nil, errors.New("a live session lost its integrity record")
	}
	root, err := c.realProject()
	if err != nil {
		return nil, err
	}
	var pins map[string]string
	if c.Release {
		pins, err = c.manifestPins()
	} else {
		pins, err = c.pinsAtHead()
	}
	if err != nil {
		return nil, err
	}
	r := &Record{Pins: pins, Project: root, Release: c.Release}
	if !c.Release {
		ref := "refs/remotes/origin/" + c.defaultBranch()
		if anchor, ok, _ := c.git("-C", c.Project, "rev-parse", "--verify", "--quiet", ref); ok && anchor != "" {
			if common, ok, _ := c.git("-C", c.Project, "rev-parse", "--path-format=absolute", "--git-common-dir"); ok && common != "" {
				r.AnchorRef, r.Anchor, r.GitDir = ref, anchor, common
			}
		}
	}
	if r.Core, err = FileSHA256(corePath); err != nil {
		return nil, err
	}
	if r.Launcher, err = FileSHA256(launcherPath); err != nil {
		return nil, err
	}
	if err := safefs.Publish(marker, []byte(root), 0o400); err != nil {
		return nil, err
	}
	return r, c.persist(r)
}

// RecordFailure keeps a failure found on a non-blocking event so the next
// blocking call denies with it. When the record cannot take it, an exclusive
// failure file beside it does, and an error means neither could.
func (c *Checker) RecordFailure(reason string) error {
	if c.RecordPath() == "" {
		return fmt.Errorf("unsafe session id %q", c.Session)
	}
	err := c.recordInRecord(reason)
	if err == nil {
		return nil
	}
	if mkErr := os.MkdirAll(c.Dir, 0o700); mkErr != nil {
		return errors.Join(err, mkErr)
	}
	f, ferr := os.OpenFile(c.failurePath(), os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o400)
	if errors.Is(ferr, os.ErrExist) {
		return nil
	}
	if ferr != nil {
		return errors.Join(err, ferr)
	}
	_, werr := f.WriteString(reason)
	return errors.Join(werr, f.Close())
}

func (c *Checker) recordInRecord(reason string) error {
	unlock, err := c.lock()
	if err != nil {
		return err
	}
	defer unlock()
	r, err := c.load()
	if err != nil {
		return err
	}
	if r == nil {
		return errors.New("no record to hold the failure")
	}
	if r.Failure != "" {
		return nil
	}
	next := *r
	next.Failure = reason
	return c.persist(&next)
}

// Unreadable state is itself a failure.
func (c *Checker) PendingFailure() string {
	if raw, err := safefs.ReadFile(c.Dir, filepath.Base(c.failurePath())); err == nil {
		if len(raw) == 0 {
			return "incomplete failure marker"
		}
		return string(raw)
	} else if !safefs.Missing(err) {
		return err.Error()
	}
	r, err := c.current()
	if err != nil {
		return err.Error()
	}
	if r == nil {
		return ""
	}
	return r.Failure
}

func (c *Checker) HasRecord() (bool, error) {
	r, err := c.current()
	return r != nil, err
}

func (c *Checker) VerifyCore(corePath, launcherPath string) Verdict {
	r, err := c.current()
	if err != nil {
		return deny("", missingRecord+err.Error())
	}
	if r == nil {
		return deny("", missingRecord+c.RecordPath())
	}
	for _, pin := range []struct{ path, want, what string }{{corePath, r.Core, "himmel"}, {launcherPath, r.Launcher, "the hook launcher"}} {
		if pin.path == "" {
			return deny("", fmt.Sprintf("%s is not known, so it cannot be compared with the session pin", pin.what))
		}
		got, err := FileSHA256(pin.path)
		if err != nil || got != pin.want {
			return deny(pin.path, fmt.Sprintf("%s differs from the binary pinned at session start (%s)", pin.what, short(pin.want)))
		}
	}
	return Verdict{OK: true}
}

func short(sum string) string {
	if len(sum) > 12 {
		return sum[:12]
	}
	return sum
}

var releaseTag = regexp.MustCompile(`^v(\d+)\.(\d+)\.(\d+)(?:-pre\.(\d+))?$`)

// releaseCommit is the newest local release tag's commit on the channel, read
// from the recorded repository without any network call.
func (c *Checker) releaseCommit(r *Record) string {
	if c.Channel != "stable" && c.Channel != "pre" {
		return ""
	}
	out, ok, err := c.inRecorded(r, "for-each-ref", "--format=%(refname:strip=2) %(objectname) %(*objectname)", "refs/tags/v*")
	if err != nil || !ok {
		return ""
	}
	best, bestRank := "", []int(nil)
	for line := range strings.SplitSeq(out, "\n") {
		f := strings.Fields(line)
		if len(f) < 2 {
			continue
		}
		m := releaseTag.FindStringSubmatch(f[0])
		if len(m) != 5 || (c.Channel == "stable" && m[4] != "") {
			continue
		}
		rank := make([]int, 4)
		for i := range 3 {
			rank[i], _ = strconv.Atoi(m[i+1])
		}
		rank[3] = int(^uint(0) >> 1)
		if m[4] != "" {
			rank[3], _ = strconv.Atoi(m[4])
		}
		if bestRank == nil || newer(rank, bestRank) {
			best, bestRank = f[len(f)-1], rank
		}
	}
	return best
}

func newer(a, b []int) bool {
	for i := range a {
		if a[i] != b[i] {
			return a[i] > b[i]
		}
	}
	return false
}
