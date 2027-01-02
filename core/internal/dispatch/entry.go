package dispatch

import (
	"errors"
	"fmt"
	"os/user"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"himmel/core/internal/chain"
	"himmel/core/internal/config"
	"himmel/core/internal/integrity"
	"himmel/core/internal/safefs"
)

// Ran is a row of the entry's list: a check that was started, or with Left one
// that its trigger left out. A left-out row keeps its place, because the caller
// compares the whole list of the index. Fault says that a check gave no answer.
type Ran struct {
	Name  string
	Fault bool
	Left  bool
}

type Entry struct {
	Deny   bool
	Ran    []Ran
	Stdout []byte
	Stderr string
}

var entryEvents = map[string]bool{
	"PreToolUse": true, "PermissionRequest": true, "UserPromptSubmit": true, "PreCompact": true,
	"PostToolUse": true, "PostToolUseFailure": true, "Stop": true, "SessionStart": true, "SessionEnd": true,
}

// ownTime is what the program gets for all checks of an entry, counted from its
// start. It stays below the 10 seconds after which the caller ends the program.
const ownTime = 9500 * time.Millisecond

// endsEntry says that no later check runs after this outcome.
func endsEntry(err error, kind chain.Kind, fault error) bool {
	return err != nil && (kind == chain.Timeout || (fault == nil && errors.Is(err, ErrHandedBack)))
}

// grantCheck spends a grant that can be used once and never refuses. After a
// fault the grant is left for the chain that runs next.
const grantCheck = "approval-grant-check.sh"

// RunEntry runs the checks of an entry's index in order. All are compared
// before the first one starts, so none runs from a damaged chain; runCheck
// looks again from the record's kept reading.
var Running atomic.Pointer[string]

func RunEntry(o Options, payload []byte) (Entry, error) {
	if o.Start.IsZero() {
		o.Start = time.Now()
	}
	r, err := newEntry(o, payload)
	if err != nil {
		return Entry{}, err
	}
	members, err := r.entryMembers()
	if err != nil {
		return Entry{}, err
	}
	if o.Event == "PreToolUse" || o.Event == "PermissionRequest" {
		if err := sameTable(payload, r.record.ToolTable); err != nil {
			return Entry{}, fmt.Errorf("the tool names cannot be translated: %w", err)
		}
	}
	if len(members) > 1 && r.call.Input["hook_event_name"] == "PreToolUse" {
		r.unroll()
	}
	r.env = hookEnv(o.Env, o.Project, r.event, r.call)
	if err := r.onceRules(members); err != nil {
		return Entry{}, err
	}
	for i := range members {
		if _, err := r.record.VerifyCheck(members[i].script); err != nil {
			return Entry{}, fmt.Errorf("%s: the file check failed: %w", members[i].base, err)
		}
	}
	var e Entry
	var said held
	var fault error
	var faulted *string
	var command parsed
	sure := false
	if slices.ContainsFunc(members, func(m member) bool { return m.index.When != nil }) {
		command, sure = r.parsedCommand()
	}
	for i := range members {
		m := &members[i]
		if fault != nil && m.base == grantCheck {
			continue
		}
		if m.index.LookForApproval {
			if err := r.lookForApproval(); err != nil {
				return Entry{}, err
			}
		}
		if sure && m.index.When != nil && !m.index.When.matches(command) && r.proven(m) {
			e.Ran = append(e.Ran, Ran{Name: m.base, Left: true})
			continue
		}
		Running.Store(&m.base)
		out, err := r.runCheck(m, len(members) > 1)
		if out.Kind != "" && out.Kind != chain.Spawn {
			e.Ran = append(e.Ran, Ran{Name: m.base, Fault: err != nil})
		}
		switch {
		case endsEntry(err, out.Kind, fault):
			return Entry{}, err
		case err != nil:
			if fault == nil {
				fault, faulted = err, &m.base
			}
		case out.Kind == chain.Deny:
			e.Deny = true
			e.Stdout, e.Stderr = refusal(out, len(members) > 1)
			return e, nil
		case len(members) == 1:
			said.addLone(r.event, m.base, out)
		default:
			said.add(m.base, out)
		}
	}
	if fault != nil {
		Running.Store(faulted)
		return Entry{}, fault
	}
	e.Stdout, e.Stderr = said.give()
	return e, nil
}

// refusal passes a check's own answer on as today's runner does. It adds no
// object of its own: Claude Code would show that in place of the check's words.
func refusal(out chain.Result, chained bool) (stdout []byte, stderr string) {
	stderr = out.Stderr
	written, said := chain.Trim(stderr), chain.BlockReason(out.Output)
	if reason := chain.Trim(said); reason != "" && (chained && written == "" || out.Unread && !strings.HasPrefix(written, reason)) {
		stderr = said + "\n" + stderr
	}
	return []byte(out.Stdout), stderr
}

// readinessRefusal is the line with which today's chain refuses when the
// readiness check gives neither silence at exit 0 nor a refusal.
func readinessRefusal(base string, out chain.Result) string {
	if base != chain.ReadinessGuard || out.Kind != chain.Crash || chain.Ended() {
		return ""
	}
	why := "rc=" + strconv.Itoa(out.Status)
	switch {
	case out.Signal != "":
		why = "signal " + out.SignalName
	case out.Status == 0:
		return "run-hook-with-bash: DENY " + base + " (output on exit 0) — readiness guard left its allow/deny protocol; failing closed.\n"
	}
	text := "run-hook-with-bash: DENY " + base + " (" + why + ") — must-run guard crashed instead of deciding; failing closed.\n"
	if said := chain.Trim(out.Stderr); said != "" {
		text += "run-hook-with-bash: " + base + " stderr: " + said + "\n"
	}
	return text
}

func newEntry(o Options, payload []byte) (*run, error) {
	if o.Harness != "claude" {
		return nil, fmt.Errorf("no report form for harness %q", o.Harness)
	}
	if !entryEvents[o.Event] {
		return nil, fmt.Errorf("unknown event %q", o.Event)
	}
	h := &Harness{ID: o.Harness}
	r := &run{opts: o, event: o.Event, harness: h, dialect: dialects[harnessDialects[o.Harness]], envNames: map[string]bool{}}
	for _, kv := range o.Env {
		k, _, _ := strings.Cut(kv, "=")
		r.envNames[k] = true
	}
	if r.bash = bashFor(o.Env); r.bash == "" {
		return nil, errors.New("no usable Bash interpreter found")
	}
	payload, err := h.translate(payload)
	if err != nil {
		return nil, err
	}
	if r.call, err = h.Normalize(payload, o.Event, o.Event); err != nil {
		return nil, fmt.Errorf("the input of %s: %w", o.Event, err)
	}
	dir, err := recordDir(o.Env)
	if err != nil {
		return nil, err
	}
	if r.record, err = integrity.OpenSessionRecord(dir, o.Project, r.call.Session); err != nil {
		return nil, err
	}
	if r.call.RawTool != "" {
		if err := r.record.VerifyToolFiles(); err != nil {
			return nil, fmt.Errorf("the tool names cannot be translated: %w", err)
		}
	}
	return r, nil
}

func recordDir(env []string) (string, error) {
	if dir := envValue(env, "HIMMEL_HOOK_INTEGRITY_DIR"); dir != "" {
		return dir, nil
	}
	home := envValue(env, "HOME")
	if home == "" {
		account, err := user.Current()
		if err != nil {
			return "", fmt.Errorf("no home for the session record: %w", err)
		}
		home = account.HomeDir
	}
	return filepath.Join(home, ".claude", "himmel", "hook-integrity"), nil
}

func (r *run) entryMembers() ([]member, error) {
	path := r.opts.IndexPath
	if !filepath.IsAbs(path) {
		path = filepath.Join(r.opts.Project, path)
	}
	raw, err := safefs.ReadPath(path)
	if err != nil {
		return nil, fmt.Errorf("the index: %w", err)
	}
	list, pinned, err := r.checkPin(path, raw)
	if err != nil {
		return nil, err
	}
	idx, err := DecodeIndex(raw)
	if err != nil {
		return nil, fmt.Errorf("the index %s: %w", path, err)
	}
	reg, err := r.entryRegistry()
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var members []member
	for _, g := range idx.Groups {
		if g.Event != r.event {
			return nil, fmt.Errorf("the index %s holds checks for %s, not for %s", path, g.Event, r.event)
		}
		for _, im := range g.Members {
			m, err := r.entryMember(im, g.ID, reg)
			if err != nil {
				return nil, err
			}
			if seen[m.script] {
				return nil, fmt.Errorf("the index names %s twice", m.base)
			}
			seen[m.script] = true
			members = append(members, m)
		}
	}
	if pinned && listOf(members) != list {
		return nil, fmt.Errorf("the list of checks and the index %s differ", path)
	}
	var longest time.Duration
	written := false
	for i := range members {
		if members[i].window == 0 || len(members) > 1 && members[i].index.window() == 0 {
			members[i].window = memberWindow(r.opts.Env, len(r.call.Member))
		}
		longest = max(longest, members[i].window)
		written = written || members[i].index.window() > 0
	}
	if !written || longest > ownTime {
		longest = ownTime
	}
	r.deadline = r.opts.withinLeft(r.opts.Start.Add(longest))
	return members, nil
}

func (r *run) entryRegistry() (*config.Registry, error) {
	raw, err := safefs.ReadPath(filepath.Join(r.opts.Project, "scripts", "guardrails", "guards.json"))
	if safefs.Missing(err) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("the guard registry: %w", err)
	}
	return config.DecodeRegistry(raw)
}

func (r *run) entryMember(im IndexMember, group string, reg *config.Registry) (member, error) {
	base := filepath.Base(im.Script)
	m := member{script: filepath.Join(r.opts.Project, im.Script), base: base, guard: im.Guard, index: im, window: im.window()}
	if im.Script != "scripts/hooks/"+base {
		return m, fmt.Errorf("the index binds check %s to %s", im.Guard, im.Script)
	}
	if reg == nil {
		return m, nil
	}
	g, ok := reg.ByID(im.Guard)
	order, placed := g.Order[group]
	switch {
	case !ok:
		return m, fmt.Errorf("the index names check %s, which the registry does not hold", im.Guard)
	case g.Script != base:
		return m, fmt.Errorf("the index binds check %s to %s, but the registry runs %q for it", im.Guard, im.Script, g.Script)
	case im.Trigger != "" && im.Trigger != g.Trigger, im.Module != "" && im.Module != g.Module, placed && im.Order != nil && *im.Order != order:
		return m, fmt.Errorf("the index and the registry describe check %s differently", im.Guard)
	}
	m.legacyKey = g.LegacyKey
	if m.window == 0 {
		m.window = time.Duration(g.TimeoutS) * time.Second
	}
	return m, nil
}

func (r *run) runCheck(m *member, chained bool) (chain.Result, error) {
	files, err := r.record.VerifyCheck(m.script)
	if err != nil {
		return chain.Result{}, fmt.Errorf("%s: the file check failed: %w", m.base, err)
	}
	bound := min(m.window, time.Until(r.deadline))
	if bound <= 0 {
		return chain.Result{Kind: chain.Timeout}, fmt.Errorf("%s: no time was left for it", m.base)
	}
	stop := time.Now().Add(bound)
	out, compared, answered := r.answerInGo(m, bound)
	files = append(files, compared...)
	if !answered && m.index.GoOnly {
		return chain.Result{}, fmt.Errorf("%s: %w", m.base, ErrHandedBack)
	}
	if !answered {
		if changed, ok := integrity.Unchanged(files); !ok {
			return chain.Result{}, fmt.Errorf("%s: %s changed before its file ran", m.base, changed)
		}
		out = chain.RunEntry(r.bash, m.script, r.call.Member, memberEnv(r.env, *m), time.Until(stop))
	}
	if out.Held && !chain.IsDeny(out.Output) {
		out.Kind = chain.Timeout
		return out, fmt.Errorf("%s: a child still held its output after %d ms", m.base, bound.Milliseconds())
	}
	if text := readinessRefusal(m.base, out); chained && text != "" {
		return chain.Result{Kind: chain.Deny, Reason: chain.Trim(text), Stderr: text, Elapsed: out.Elapsed}, nil
	}
	// Only a refusal is given before the files are compared again.
	if out.Kind == chain.Deny {
		return out, nil
	}
	if changed, ok := integrity.Unchanged(files); !ok {
		return out, fmt.Errorf("%s: %s changed while the check ran", m.base, changed)
	}
	switch out.Kind {
	case chain.Allow:
		return out, nil
	case chain.Timeout:
		return out, fmt.Errorf("%s: no answer within %d ms (%s)", m.base, bound.Milliseconds(), out.Reason)
	case chain.Spawn:
		return out, fmt.Errorf("%s: could not start under %s: %s", m.base, r.bash, out.Reason)
	}
	return out, fmt.Errorf("%s: ended without an answer (%s) %s", m.base, out.Reason, firstLine(out.Stderr))
}
