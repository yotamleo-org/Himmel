package dispatch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"

	"himmel/core/internal/config"
	"himmel/core/internal/safefs"
)

type activation int

const (
	activated activation = iota
	inert
	unbound // refuse, retaining only the runtime's hard guards on blocking calls
	refused
)

type scope struct {
	state  activation
	engine *config.EngineRecord
	notice string
}

const (
	orphanText    = "himmel: this repository was activated here but its record is missing; no repair command ships yet, so restore the record"
	inertText     = "himmel: this repository is not activated on this machine; its himmel guards are inactive here"
	notInstalled  = "himmel: not installed on this machine; this repository's himmel guards are inactive here"
	wireLockWait  = 2 * time.Second
	maxRecordScan = 256
)

var projectID = regexp.MustCompile(`^[A-Za-z0-9-]{1,64}$`)

func refuse(format string, args ...any) scope {
	return scope{state: refused, notice: fmt.Sprintf(format, args...)}
}

// installed reports the login home's install stamp. Only that home supplies the
// runtime, records and wire binary. A stamp under $HOME alone still marks the
// machine installed, so it refuses: an altered $HOME can neither un-install
// himmel nor stand in for the account.
func (r *run) installed() (bool, *scope) {
	stamped := func(home string) (bool, error) {
		if !filepath.IsAbs(home) {
			return false, nil
		}
		_, err := safefs.ReadFile(filepath.Join(home, ".himmel"), "installed")
		if safefs.Missing(err) {
			return false, nil
		}
		return err == nil, err
	}
	ok, err := stamped(r.opts.Home)
	if err == nil && !ok {
		var other bool
		if other, err = stamped(envValue(r.opts.Env, "HOME")); other {
			s := refuse("himmel: $HOME has an install stamp but the account home does not; refusing to trust $HOME")
			return false, &s
		}
	}
	if err != nil {
		s := refuse("himmel: unreadable install stamp: %v", err)
		return false, &s
	}
	return ok, nil
}

func regular(path string) bool {
	st, err := os.Lstat(path)
	return err == nil && st.Mode().IsRegular()
}

func maintainerCheckout(dir string) bool {
	return regular(filepath.Join(dir, "scripts", "guardrails", "guards.json"))
}

func (r *run) resolveScope() scope {
	project := r.opts.Config.Project
	installed, refusal := r.installed()
	if refusal != nil {
		return *refusal
	}
	if !installed {
		if cwd := r.call.Cwd; cwd != "" && maintainerCheckout(cwd) {
			project = cwd
		}
		if maintainerCheckout(project) {
			return refuse("himmel: this maintainer checkout has no install stamp (~/.himmel/installed), so nothing vouches for the runtime; refusing. No install command ships yet for %s", project)
		}
		return scope{state: inert, notice: notInstalled}
	}
	s := r.projectState(project, r.opts.Home, true)
	if cwd := r.call.Cwd; s.state == inert && cwd != "" && filepath.Clean(cwd) != filepath.Clean(project) {
		if other := r.projectState(cwd, r.opts.Home, true); other.state != inert {
			r.opts.Config.Project = cwd
			return other
		}
		if maintainerCheckout(cwd) {
			return refuse("himmel: the working checkout is not activated on this machine; refusing")
		}
	}
	if s.state == inert && maintainerCheckout(project) {
		return refuse("himmel: this maintainer checkout is not activated on this machine (%s); refusing", s.notice)
	}
	return s
}

func (r *run) projectState(dir, home string, firstContact bool) scope {
	common, err := config.GitCommonDir(dir, r.deadline)
	if err != nil {
		return refuse("himmel: cannot resolve the git directory of %s (%v); failing closed", dir, err)
	}
	if common == "" {
		// A moved or broken .git must not turn an activated path inert.
		if listed, listErr := recordListing(home, dir); listErr != nil {
			return refuse("himmel: cannot read the engine records (%v); failing closed", listErr)
		} else if listed {
			return refuse("%s", orphanText)
		}
		return scope{state: inert, notice: inertText}
	}
	idDir := filepath.Join(common, "himmel")
	raw, err := safefs.ReadFile(idDir, "project-id")
	switch {
	case err == nil:
		id := strings.TrimSpace(string(raw))
		if !projectID.MatchString(id) {
			return refuse("himmel: %s/project-id is not a project id; failing closed", idDir)
		}
		return r.recordState(home, id, dir, primaryRoot(common))
	case !safefs.Missing(err):
		return refuse("himmel: cannot read %s/project-id (%v); failing closed", idDir, err)
	}
	if listed, recordListingErr := recordListing(home, dir, primaryRoot(common)); recordListingErr != nil {
		return refuse("himmel: cannot read the engine records (%v); failing closed", recordListingErr)
	} else if listed {
		return refuse("%s", orphanText)
	}
	active, err := config.OverlayActivates(dir, r.deadline)
	if err != nil {
		return refuse("himmel: cannot read .himmel/project.conf (%v); failing closed", err)
	}
	if !active {
		return scope{state: inert, notice: inertText}
	}
	if !firstContact {
		return refuse("himmel: this repository's team activates himmel, but it is not wired here; no wire command ships yet")
	}
	return r.firstContact(dir, home, idDir)
}

func (r *run) recordState(home, id, dir, primary string) scope {
	raw, err := safefs.ReadFile(filepath.Join(home, ".himmel", "projects", id), "policy.json")
	if safefs.Missing(err) {
		return refuse("%s", orphanText)
	}
	if err != nil {
		return refuse("himmel: cannot read the engine record for %s (%v); failing closed", id, err)
	}
	if r.event == "SessionStart" {
		if validateErr := Validate(raw); validateErr != nil {
			return refuse("invalid engine: %v", validateErr)
		}
	}
	rec, err := config.DecodeEngineRecord(raw)
	if err != nil {
		return refuse("himmel: the engine record for %s fails its schema (%v); failing closed", id, err)
	}
	if rec.ID != id {
		return refuse("himmel: the engine record for %s names project %s; failing closed", id, rec.ID)
	}
	// Schema 1 permits an active record without paths. An unbound
	// record must never deactivate a repository.
	resolved, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return refuse("himmel: cannot resolve project path: %v", err)
	}
	bound := listsPath(rec.Paths, resolved) || primary != "" && listsPath(rec.Paths, primary)
	if rec.Paths == nil && *rec.Activated {
		listed, scanErr := recordListing(home, resolved)
		if scanErr != nil {
			return refuse("himmel: cannot check the project binding: %v", scanErr)
		}
		bound = !listed
	}
	if !bound {
		return scope{state: unbound, notice: fmt.Sprintf("himmel: project-id %s does not bind this repository; refusing", id)}
	}
	if !*rec.Activated && rec.Scope == "project-shared" {
		active, confErr := config.OverlayActivates(dir, r.deadline)
		if confErr != nil {
			return refuse("unreadable project overlay: %v", confErr)
		}
		if active {
			return scope{state: activated, engine: rec}
		}
	}
	if !*rec.Activated {
		return scope{state: inert, notice: "himmel: this repository's engine record deactivates himmel here"}
	}
	return scope{state: activated, engine: rec}
}

func primaryRoot(common string) string {
	if filepath.Base(common) != ".git" {
		return ""
	}
	root, err := filepath.EvalSymlinks(filepath.Dir(common))
	if err != nil {
		return ""
	}
	return root
}

func listsPath(paths []string, resolved string) bool {
	for _, p := range paths {
		if !filepath.IsAbs(p) || filepath.Clean(p) != p {
			continue
		}
		recorded, err := filepath.EvalSymlinks(p)
		if err != nil {
			continue
		}
		if recorded == resolved || strings.HasPrefix(resolved, strings.TrimSuffix(recorded, "/")+"/") {
			return true
		}
	}
	return false
}

// recordListing reports whether an engine record lists dir's resolved path or
// a parent of it, even if the project-id file was deleted or replaced.
func recordListing(home, dir string, also ...string) (bool, error) {
	root := filepath.Join(home, ".himmel", "projects")
	entries, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	resolved, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return false, err
	}
	for i, e := range entries {
		if i >= maxRecordScan {
			return false, fmt.Errorf("more than %d engine records", maxRecordScan)
		}
		if e.Type()&os.ModeSymlink != 0 {
			return false, fmt.Errorf("%w: symlinked project entry %q", safefs.ErrUnsafe, e.Name())
		}
		if !e.IsDir() {
			continue
		}
		raw, err := safefs.ReadFile(filepath.Join(root, e.Name()), "policy.json")
		if safefs.Missing(err) {
			continue
		}
		if err != nil {
			return false, err
		}
		var rec struct {
			Paths []string `json:"paths"`
		}
		if err := json.Unmarshal(raw, &rec); err != nil {
			return false, err
		}
		if listsPath(rec.Paths, resolved) || slices.ContainsFunc(also, func(p string) bool { return listsPath(rec.Paths, p) }) {
			return true, nil
		}
	}
	return false, nil
}

func (r *run) firstContactSetting(home string) string {
	raw, err := safefs.ReadFile(filepath.Join(home, ".himmel"), "config.json")
	if safefs.Missing(err) {
		return "auto"
	}
	var cfg struct {
		FirstContact *string `json:"firstContact"`
	}
	if err != nil || json.Unmarshal(raw, &cfg) != nil {
		return "ask"
	}
	if cfg.FirstContact == nil {
		return "auto"
	}
	return *cfg.FirstContact
}

// Serialize wiring and require the config engine to publish an active record.
func (r *run) firstContact(dir, home, idDir string) scope {
	if setting := r.firstContactSetting(home); setting != "auto" {
		return refuse("himmel: this repository's team activates himmel here and first contact is set to %q; no wire command ships yet", setting)
	}
	if err := os.MkdirAll(idDir, 0o700); err != nil {
		return refuse("himmel: first contact cannot create %s (%v); no wire command ships yet", idDir, err)
	}
	path := filepath.Join(idDir, ".wire.lock")
	fd, err := syscall.Open(path, syscall.O_CREAT|syscall.O_RDWR|syscall.O_CLOEXEC|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0o600)
	if err != nil {
		return refuse("himmel: cannot open first-contact lock: %v", err)
	}
	defer func() { _ = syscall.Close(fd) }()
	var info syscall.Stat_t
	if err = syscall.Fstat(fd, &info); err != nil || info.Mode&syscall.S_IFMT != syscall.S_IFREG {
		return refuse("himmel: first-contact lock must be a regular file")
	}
	wait := minTime(time.Now().Add(wireLockWait), r.deadline)
	for {
		err = syscall.Flock(fd, syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return refuse("himmel: cannot lock first contact: %v", err)
		}
		remaining := time.Until(wait)
		if remaining <= 0 {
			return refuse("himmel: setup in progress; retry")
		}
		time.Sleep(min(20*time.Millisecond, remaining))
	}
	defer func() { _ = syscall.Flock(fd, syscall.LOCK_UN) }()
	if _, err := safefs.ReadFile(idDir, "project-id"); err == nil {
		return r.projectState(dir, home, false)
	} else if !safefs.Missing(err) {
		return refuse("cannot recheck project-id: %v", err)
	}
	ctx, cancel := context.WithDeadline(context.Background(), r.deadline)
	defer cancel()
	wire := filepath.Join(home, ".himmel", "bin", "himmel")
	cmd := exec.CommandContext(ctx, wire, "wire", "--first-contact") //nolint:gosec // G204: the installed config engine under the stamped home.
	cmd.Dir = dir
	cmd.Env = r.opts.Env
	cmd.WaitDelay = 100 * time.Millisecond
	if err := cmd.Run(); err != nil {
		return refuse("himmel: first-contact wiring failed (%v); no wire command ships yet", err)
	}
	s := r.projectState(dir, home, false)
	if s.state != activated {
		return refuse("himmel: first-contact wiring left this repository unactivated (%s); no wire command ships yet", s.notice)
	}
	s.notice = "himmel: wired this repository on first contact"
	return s
}
