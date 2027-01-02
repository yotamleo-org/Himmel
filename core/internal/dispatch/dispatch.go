// Package dispatch selects verified guards and merges their decisions.
package dispatch

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"himmel/core/internal/chain"
	"himmel/core/internal/config"
	"himmel/core/internal/guards"
	"himmel/core/internal/integrity"
	"himmel/core/internal/telemetry"
)

const (
	defaultMemberTimeout = 15 * time.Second
	defaultChainBudget   = 50 * time.Second
	defaultEntryTimeout  = 60 * time.Second
	defaultEntryMargin   = 5 * time.Second
	minMemberTimeout     = 500 * time.Millisecond
	sizeScaleFreeBytes   = 4096
	sizeScaleMaxExtra    = 30 * time.Second
	declaredStretch      = 4
	killWait             = 1500 * time.Millisecond
	MinDeclaredEntryS    = 61
	MaxDeclaredEntryS    = 600
)

// A variable so a test can fire the join timer while a member still runs.
var joinGrace = 2 * time.Second

// Himmel deleted these. A hook list from before still names them, and a name here is passed over when its file is gone.
var removedChecks = map[string]bool{
	"allow-thread-resolve.sh":            true,
	"auto-arm-on-subagent-cap.sh":        true,
	"block-bank-lift-writes.sh":          true,
	"block-bare-qmd-query.sh":            true,
	"block-busy-loop.sh":                 true,
	"block-chokepoint-env-prefix.sh":     true,
	"block-edit-live-settings.sh":        true,
	"block-jira-compound-write.sh":       true,
	"block-leg-askuserquestion.sh":       true,
	"block-merged-pr-commit.sh":          true,
	"block-new-comment-edit.sh":          true,
	"block-rogue-claude-schedule.sh":     true,
	"block-subagent-release-operator.sh": true,
	"block-t3code-unwatch-open-pr.sh":    true,
	"block-tail-pipe-on-gates.sh":        true,
	"block-unbounded-tmp-walk.sh":        true,
	"block-unexpanded-file-path.sh":      true,
	"block-worker-askuserquestion.sh":    true,
	"block-worker-write-fence.sh":        true,
	"bus-deliver-hook.sh":                true,
	"bus-deliver-sessionstart.sh":        true,
	"check-cr-marker-on-pr-create.sh":    true,
	"chief-precompact-snapshot.sh":       true,
	"claudex-inbox-hook.sh":              true,
	"claudex-inbox-sessionstart.sh":      true,
	"console-compact-reinject.sh":        true,
	"console-precompact-snapshot.sh":     true,
	"detect-dirty-primary.sh":            true,
	"guard-agent-model.sh":               true,
	"guard-bus-store.sh":                 true,
	"guard-chief-ctl-role.sh":            true,
	"guard-chief-foreground.sh":          true,
	"guard-decision-number.sh":           true,
	"guard-identical-denied-retry.sh":    true,
	"guard-implementor-dispatch.sh":      true,
	"guard-judge-write-scope.sh":         true,
	"guard-judge-writes.sh":              true,
	"guard-leg-context-handoff.sh":       true,
	"guard-leg-wakeup.sh":                true,
	"guard-memory-capture.sh":            true,
	"guard-merge-compound.sh":            true,
	"guard-pr-check-literal.sh":          true,
	"guard-retask-channel.sh":            true,
	"guard-subagent-model.sh":            true,
	"guard-t3-route.sh":                  true,
	"guard-worker-milestone-message.sh":  true,
	"inject-minerva-critic.sh":           true,
	"inject-search-tools-note.sh":        true,
	"memory-bash-line-check.sh":          true,
	"memory-index-state-notice.sh":       true,
	"orchestrator-inline-guard.sh":       true,
	"read-clamp-failure.sh":              true,
	"read-clamp.sh":                      true,
	"record-read-clamp.sh":               true,
	"redirect-webfetch-walled-hosts.sh":  true,
	"require-quiet-run.sh":               true,
	"speak-reply.sh":                     true,
	"steer-t3-tool-calls.sh":             true,
	"stop-console-idle-guard.sh":         true,
	"suggest-missing-path.sh":            true,
	"trigger-cr-on-pr-create.sh":         true,
	"trigger-cr-on-push.sh":              true,
}

// Both this list and registry mustRun flags establish a mandatory member.
var mustRunMembers = map[string]bool{
	"block-read-secrets.sh": true, "block-destructive-commands.sh": true, "block-git-stash.sh": true,
	"guard-outside-issue-create.sh":     true,
	"block-write-into-main-checkout.sh": true, "guard-relay-writes.sh": true, "block-edit-on-main.sh": true,
	"block-himmel-config-writes.sh": true,
	"block-agy-salus-egress.sh":     true,
	chain.ReadinessGuard:            true,
}

// neverSkip members run even where the project's guards are inactive.
var neverSkip = map[string]bool{chain.ReadinessGuard: true, "guard-chief-kill.sh": true}

var blockingEvents = map[string]bool{
	"PreToolUse": true, "PermissionRequest": true, "UserPromptSubmit": true, "PreCompact": true,
	"pre-commit": true, "commit-msg": true, "pre-push": true,
}

func IsBlocking(event string) bool { return blockingEvents[event] }

// timedEvents is the wrapper's pinned_events. An index on one of them runs only
// when the program is told its time left, so that a program too old to compare
// the pin file can't answer there. It is not the list of blocking events.
const timedEvents = "PreToolUse PermissionRequest UserPromptSubmit"

func NeedsTimeLeft(event string) bool {
	return slices.Contains(strings.Fields(timedEvents), event)
}

// EndsBefore is how long before the caller's time is over the checks are gone.
const EndsBefore = 500 * time.Millisecond

func (o Options) withinLeft(deadline time.Time) time.Time {
	if o.Left == 0 {
		return deadline
	}
	return minTime(deadline, o.Start.Add(o.Left-EndsBefore))
}

type Options struct {
	Harness       string
	Event         string
	Project       string
	Chain         []string
	Lifecycle     bool
	IndexPath     string
	ReportPath    string
	EntryTimeoutS int
	Left          time.Duration // what the caller has left; 0 when it did not say
	Config        config.LoadOptions
	StateDir      string
	CorePath      string
	LauncherPath  string
	Home          string
	ReleaseHome   string
	Env           []string
	Start         time.Time
	GroupHook     func(group string)
}

type Decision struct {
	Event  telemetry.Event
	Deny   bool
	Stdout []byte
	Stderr string
}

type member struct {
	script    string
	base      string
	guard     string
	legacyKey string
	tier      string
	role      string
	mustRun   bool
	mode      string
	window    time.Duration
	lone      bool
	index     IndexMember
	// verified is the verdict of verifyChain, good while its files are unchanged.
	verified integrity.Verdict
}

type run struct {
	opts      Options
	event     string
	harness   *Harness
	dialect   *dialect
	call      Call
	env       []string
	envNames  map[string]bool
	bash      string
	checker   *integrity.Checker
	record    *integrity.SessionRecord
	checkerMu sync.Mutex
	resolver  *config.Resolver
	scope     scope
	inertOnly bool
	declared  bool

	deadlineMu       sync.Mutex
	deadline         time.Time
	declaredDeadline time.Time

	// ctx ends when the join timer abandons the groups.
	ctx context.Context

	// shared is what the Go checks of this event have read of the call.
	shared guards.Shared
}

type groupResult struct {
	logs      []telemetry.Member
	id        string
	deny      bool
	reasons   []string
	emitters  []emitter
	warnings  []string
	stderr    []string
	lifecycle []string
}

func envDuration(env []string, name string, def time.Duration) time.Duration {
	if ms, err := strconv.ParseFloat(envValue(env, name), 64); err == nil && ms > 0 {
		return time.Duration(ms * float64(time.Millisecond))
	}
	return def
}

func bashFor(env []string) string {
	return chain.ResolveBash(envValue(env, "PATH"), envValue(env, "CLAUDE_PROJECT_DIR"), envValue(env, "HOME"))
}

func envValue(env []string, name string) string {
	for _, kv := range env {
		if k, v, ok := strings.Cut(kv, "="); ok && k == name {
			return v
		}
	}
	return ""
}

// Reserve max(5s, T/12) on a declared timeout. Only a mandatory
// member can extend the fast deadline.
func entryDeadlines(o Options) (fast, declared time.Time) {
	fast = o.Start.Add(envDuration(o.Env, "RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS", defaultEntryTimeout) -
		envDuration(o.Env, "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS", defaultEntryMargin))
	fast = o.withinLeft(fast)
	if o.EntryTimeoutS <= 0 {
		return fast, time.Time{}
	}
	d := time.Duration(o.EntryTimeoutS) * time.Second
	margin := envDuration(o.Env, "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS", max(defaultEntryMargin, d/12))
	return fast, o.Start.Add(d - margin)
}

// ReadBy is when the input of a call must have ended: the entry's deadline.
func ReadBy(o Options) time.Time {
	if o.Start.IsZero() {
		o.Start = time.Now()
	}
	fast, declared := entryDeadlines(o)
	if declared.IsZero() {
		return fast
	}
	return minTime(fast, declared)
}

func memberWindow(env []string, payloadBytes int) time.Duration {
	if pinned := envDuration(env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS", 0); pinned > 0 {
		return pinned
	}
	over := max(0, payloadBytes-sizeScaleFreeBytes)
	extra := min(sizeScaleMaxExtra, time.Duration(over)*time.Second/1024)
	return defaultMemberTimeout + extra
}

// Errors leave the launcher responsible for crash handling.
func Dispatch(o Options, payload []byte) (Decision, error) {
	if o.Start.IsZero() {
		o.Start = time.Now()
	}
	if !safeHarnessID.MatchString(o.Harness) {
		return Decision{}, fmt.Errorf("unknown harness %q", o.Harness)
	}
	dialectName, ok := harnessDialects[o.Harness]
	if !ok {
		return Decision{}, fmt.Errorf("unsupported harness %q", o.Harness)
	}
	// A session pin is needed to read the descriptor. Only known notifications
	// can fail open before we have a usable session id.
	event := o.Event
	if !IsBlocking(event) && event != "Stop" && event != "SessionStart" && event != "PostToolUse" && event != "PostToolUseFailure" && (event != "SessionEnd" || o.Harness == "antigravity") {
		return Decision{}, fmt.Errorf("harness %s does not map event %q", o.Harness, event)
	}
	fast, declared := entryDeadlines(o)
	r := &run{opts: o, event: event, harness: &Harness{ID: o.Harness}, dialect: dialects[dialectName],
		deadline: fast, declaredDeadline: declared, declared: !declared.IsZero()}
	if r.declared {
		r.deadline = minTime(fast, declared)
	}
	r.envNames = map[string]bool{}
	for _, kv := range o.Env {
		k, _, _ := strings.Cut(kv, "=")
		r.envNames[k] = true
	}
	session, err := sessionID(payload)
	if err != nil {
		return r.failClosed("himmel: invalid hook payload: " + err.Error()), nil
	}
	r.call.Session = session
	if d, ok := r.verifySession(); !ok {
		return d, nil
	}
	descPath := filepath.Join(o.Project, "scripts", "harnesses", o.Harness+".json")
	descRaw, v := r.checker.ReadVerified(descPath)
	if !v.OK {
		return r.integrityFailure(descPath, v), nil
	}
	if event == "SessionStart" {
		if validateErr := Validate(descRaw); validateErr != nil {
			return r.integrityFailure(descPath, integrity.Verdict{Reason: validateErr.Error(), RelPath: descPath}), nil
		}
	}
	h, err := DecodeHarness(o.Harness, descRaw)
	if err != nil || *h.DenyDialect != dialectName {
		return r.failClosed("himmel: invalid harness descriptor"), nil
	}
	r.harness = h
	canonical, err := h.CanonicalEvent(o.Event)
	if err != nil {
		return Decision{}, err
	}
	if IsBlocking(o.Event) != IsBlocking(canonical) {
		return Decision{}, fmt.Errorf("conflicting event identity %s", o.Event)
	}
	r.event = canonical
	if payload, err = h.translate(payload); err != nil {
		return r.failClosed("himmel: " + err.Error()), nil
	}
	if r.call, err = h.Normalize(payload, o.Event, canonical); err != nil {
		return r.failClosed("himmel: refusing a malformed " + event + " payload (" + err.Error() + "); no guard can evaluate it"), nil
	}
	r.unroll()
	if r.call.Cwd != "" && !filepath.IsAbs(r.call.Cwd) {
		return r.failClosed("himmel: cwd must be absolute"), nil
	}
	if project := envValue(o.Env, "CLAUDE_PROJECT_DIR"); project != "" {
		r.opts.Config.Project = project
	} else if r.opts.Config.Project == "" {
		r.opts.Config.Project = o.Project
	}

	d := r.dispatch()
	if r.scope.state == unbound && IsBlocking(r.event) {
		// A runtime guard can provide a more specific denial, but no
		// outcome can authorize a call with a broken project binding.
		if !d.Deny {
			d = r.refuse(r.scope.notice)
		} else {
			d.Stderr = r.scope.notice + "\n" + d.Stderr
		}
	}
	d.Event.Tool = r.call.RawTool
	d.Event.Session = r.call.Session
	d.Event.Repo = r.opts.Config.Project
	d.Event.CallID, _ = r.call.Input["tool_use_id"].(string)
	d.Event.Summary = r.call.Tool + " " + r.call.Command
	if r.event == "PostToolUseFailure" {
		d.Event.Command = r.call.Command
		d.Event.Error, _ = r.call.Input["error"].(string)
		d.Event.Interrupted, _ = r.call.Input["is_interrupt"].(bool)
	}
	return d, nil
}

func (r *run) unroll() {
	if r.opts.Event != "PreToolUse" || r.call.Tool != "Bash" || r.call.Command == "" {
		return
	}
	if unrolled, ok := chain.Unroll(r.call.Command, r.envNames); ok {
		if c, err := r.call.withCommand(unrolled); err == nil {
			r.call = c
		}
	}
}

func minTime(a, b time.Time) time.Time {
	if b.Before(a) {
		return b
	}
	return a
}

func (r *run) entryDeadline() time.Time {
	r.deadlineMu.Lock()
	defer r.deadlineMu.Unlock()
	return r.deadline
}

func (r *run) refuse(reason string) Decision {
	return Decision{Deny: true, Stdout: encode(r.dialect.deny(r.event, reason)), Stderr: reason + "\n"}
}

func (r *run) failClosed(reason string) Decision {
	if IsBlocking(r.event) {
		return r.refuse(reason)
	}
	return Decision{Stderr: reason + "\n"}
}

func (r *run) integrityFailure(path string, v integrity.Verdict) Decision {
	msg := integrity.Message(path, v)
	if IsBlocking(r.event) {
		return r.refuse(msg + r.closingLine(v))
	}
	return Decision{Stderr: msg + "\n" + r.recordFailure(msg+integrity.ClosingLine(v, integrity.EveryCall)) + "\n"}
}

func (r *run) closingLine(v integrity.Verdict) string {
	if r.event != "PreToolUse" {
		return ""
	}
	return integrity.ClosingLine(v, r.call.Tool)
}

func (r *run) recordFailure(msg string) string {
	r.checkerMu.Lock()
	defer r.checkerMu.Unlock()
	if err := r.checker.RecordFailure(msg); err != nil {
		return "himmel: FAULT: this failure could not be recorded (" + err.Error() + "); nothing vouches for this session's guards"
	}
	return "himmel: the failure is recorded; the next blocking call denies."
}

func (r *run) dispatch() Decision {
	r.bash = bashFor(r.opts.Env)
	if r.bash == "" {
		return r.failClosed("himmel: no usable Bash interpreter found; refusing to run hooks")
	}
	notice := ""
	sessionProject := r.opts.Config.Project
	// An explicit chain skips scope resolution, but not the stamp check.
	_, refusal := r.installed()
	if len(r.opts.Chain) == 0 || refusal != nil {
		if refusal != nil {
			r.scope = *refusal
		} else {
			r.scope = r.resolveScope()
		}
		switch r.scope.state {
		case unbound:
			if IsBlocking(r.event) {
				break
			}
			fallthrough
		case refused:
			if r.event == "SessionStart" {
				return Decision{Stderr: r.scope.notice + "\n" + r.recordFailure(r.scope.notice) + "\n"}
			}
			return r.failClosed(r.scope.notice)
		case inert:
			r.inertOnly = true
			notice = r.inertNotice()
		default:
			if r.scope.notice != "" {
				notice = r.scope.notice + "\n"
			}
		}
	}
	r.env = hookEnv(r.opts.Env, sessionProject, r.event, r.call)
	cfg := r.opts.Config
	regPath := cfg.RegistryPath
	if regPath == "" {
		regPath = filepath.Join(r.opts.Project, "scripts", "guardrails", "guards.json")
	}
	regRaw, v := r.checker.ReadVerified(regPath)
	if !v.OK {
		return r.integrityFailure(regPath, v)
	}
	if r.event == "SessionStart" {
		if err := Validate(regRaw); err != nil {
			return r.integrityFailure(regPath, integrity.Verdict{Reason: err.Error(), RelPath: regPath})
		}
	}
	cfg.RegistryPath, cfg.RegistryBytes, cfg.Deadline = regPath, regRaw, r.entryDeadline()
	if r.scope.engine != nil {
		cfg.Engine, cfg.EnginePath = r.scope.engine, ""
	}
	resolver, err := config.Load(cfg)
	if err != nil {
		return r.failClosed("himmel: cannot read the guard registry or engine record (" + err.Error() + "); failing closed")
	}
	r.resolver = resolver
	groups, d, ok := r.groups()
	if !ok {
		return d
	}
	planned, err := r.preflight(groups)
	if err != nil {
		return r.failClosed("himmel: " + err.Error() + "; refusing to run the chain")
	}
	if damaged, found := r.verifyChain(groups, planned); found {
		d = r.answer(damaged)
	} else {
		d = r.runAll(groups, planned)
	}
	d.Stderr = notice + d.Stderr
	return d
}

func (r *run) inertNotice() string {
	dir := r.opts.StateDir
	if dir == "" {
		dir, _ = integrity.DefaultDir()
	}
	if dir == "" || os.MkdirAll(dir, 0o700) != nil || !takeOnce(dir, r.call.Session, "inert-notified") {
		return ""
	}
	return r.scope.notice + "\n"
}

func (r *run) indexPath() string {
	if r.opts.IndexPath != "" {
		return r.opts.IndexPath
	}
	return filepath.Join(r.opts.Project, "registry", "guards.index.json")
}

func (r *run) runAll(groups []Group, planned [][]member) Decision {
	results := make([]groupResult, len(groups))
	var wg sync.WaitGroup
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	r.ctx = ctx
	for i, g := range groups {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = r.runGroup(g, planned[i])
		}()
	}
	done := make(chan struct{})
	go func() {
		wg.Wait()
		close(done)
	}()
	stop := r.entryDeadline()
	if r.declared {
		stop = r.declaredDeadline
	}
	timer := time.NewTimer(time.Until(stop) + joinGrace)
	defer timer.Stop()
	select {
	case <-done:
		return r.answer(results)
	case <-timer.C:
		// Members run in their own process groups and would outlive this process.
		cancel()
		select {
		case <-done:
		case <-time.After(killWait):
		}
		return r.failClosed("himmel: the guard groups did not finish before the entry deadline; failing closed")
	}
}

// answer merges the groups' results and names what each check did.
func (r *run) answer(results []groupResult) Decision {
	d := r.merge(results)
	for i := range results {
		d.Event.Members = append(d.Event.Members, results[i].logs...)
		if results[i].deny && d.Event.DenyMember == "" && len(results[i].logs) > 0 {
			d.Event.DenyMember = results[i].logs[len(results[i].logs)-1].Name
		}
	}
	return d
}

// verifyChain compares every planned check with the session's pins before the
// first one starts, also those this call's trigger leaves out. When one can't
// be vouched for, it returns the results that answer the call with none run.
// A failure that integrityException lets pass is left to runMember.
func (r *run) verifyChain(groups []Group, planned [][]member) ([]groupResult, bool) {
	results := make([]groupResult, len(planned))
	found := false
	for i := range planned {
		res := &results[i]
		res.id = groups[i].ID
		for j := range planned[i] {
			m := &planned[i][j]
			m.verified = r.verifyMember(m.script)
			if m.verified.OK {
				continue
			}
			if skip, _ := r.integrityException(m.script, m.verified); skip {
				continue
			}
			found = true
			res.logs = append(res.logs, telemetry.Member{Name: m.base, Outcome: "s"})
			row := &res.logs[len(res.logs)-1]
			stop := r.memberIntegrityFailure(*m, m.verified, res)
			if stop {
				row.Outcome, row.Reason = "d", res.reasons[len(res.reasons)-1]
				break
			}
			row.Reason = res.warnings[len(res.warnings)-1]
		}
	}
	if found && !IsBlocking(r.event) {
		results[0].warnings = append(results[0].warnings, "himmel: none of the chain's checks was run, because one of them cannot be vouched for.")
	}
	return results, found
}

func (r *run) verifySession() (Decision, bool) {
	dir := r.opts.StateDir
	if dir == "" {
		var err error
		if dir, err = integrity.DefaultDir(); err != nil {
			return r.failClosed("himmel: no home for the integrity record; failing closed"), false
		}
	}
	c := &integrity.Checker{Release: r.opts.ReleaseHome != "", Dir: dir, Project: r.opts.Project, Session: r.call.Session, Deadline: r.entryDeadline(), Channel: envValue(r.opts.Env, "HIMMEL_UPDATE_CHANNEL")}
	if c.RecordPath() == "" {
		return r.failClosed(fmt.Sprintf("himmel: unsafe session id %q; failing closed", r.call.Session)), false
	}
	has, err := c.HasRecord()
	if err != nil {
		return r.failClosed("himmel: the session's integrity record is unreadable (" + err.Error() + "); failing closed"), false
	}
	if !has {
		if _, err := c.Pin(r.opts.CorePath, r.opts.LauncherPath); err != nil {
			return r.failClosed("himmel: could not pin this session's integrity record (" + err.Error() + "); failing closed"), false
		}
	}
	if v := c.VerifyCore(r.opts.CorePath, r.opts.LauncherPath); !v.OK {
		reason := "himmel: " + v.Reason + "; a live session is never moved to another core"
		if IsBlocking(r.event) {
			return r.refuse(reason), false
		}
		r.checker = c
		return Decision{Stderr: reason + "\n" + r.recordFailure(reason) + "\n"}, false
	}
	if f := c.PendingFailure(); f != "" && IsBlocking(r.event) {
		return r.refuse("himmel: an earlier integrity failure in this session stands: " + f), false
	}
	r.checker = c
	return Decision{}, true
}

func (r *run) groups() ([]Group, Decision, bool) {
	if len(r.opts.Chain) > 0 {
		g := Group{ID: "chain", Event: r.event}
		for _, s := range r.opts.Chain {
			g.Members = append(g.Members, IndexMember{Script: s})
		}
		return []Group{g}, Decision{}, true
	}
	path := r.indexPath()
	var raw []byte
	var v integrity.Verdict
	if r.opts.ReleaseHome != "" && r.scope.engine != nil {
		path = filepath.Join(r.opts.ReleaseHome, "projects", r.scope.engine.ID, "index.json")
		raw, v = r.checker.ReadProjectIndex(r.opts.ReleaseHome, r.scope.engine.ID)
	} else {
		raw, v = r.checker.ReadVerified(path)
	}
	if !v.OK {
		return nil, r.integrityFailure(path, v), false
	}
	if r.event == "SessionStart" {
		if err := Validate(raw); err != nil {
			return nil, r.integrityFailure(path, integrity.Verdict{Reason: err.Error(), RelPath: path}), false
		}
	}
	idx, err := DecodeIndex(raw)
	if err != nil {
		return nil, r.failClosed("himmel: guard index " + path + ": " + err.Error() + "; failing closed"), false
	}
	// A SessionStart matcher names the payload's source, not a tool.
	subject := r.call.RawTool
	if r.event == "SessionStart" {
		subject, _ = r.call.Input["source"].(string)
	}
	return idx.Select(r.event, r.harness.ID, subject), Decision{}, true
}

func (r *run) member(im IndexMember, group string, indexed bool) (member, error) {
	script := im.Script
	if !filepath.IsAbs(script) {
		script = filepath.Join(r.opts.Project, script)
	}
	base := filepath.Base(script)
	out := member{script: script, base: base, tier: config.TierHard, mustRun: mustRunMembers[base], mode: config.ModeEnforce, index: im}
	out.window = im.window()
	g, ok := r.resolver.GuardByScript(base)
	if indexed {
		if g, ok = r.resolver.GuardByID(im.Guard); !ok {
			return out, fmt.Errorf("the index names guard %s, which the registry does not hold", im.Guard)
		}
		if g.Script != base || im.Script != "scripts/hooks/"+base {
			return out, fmt.Errorf("the index binds guard %s to %s, but the registry runs %q for it", g.ID, im.Script, g.Script)
		}
		if im.Trigger != "" && im.Trigger != g.Trigger {
			return out, fmt.Errorf("trigger mismatch for %s", g.ID)
		}
		out.index.Trigger = g.Trigger
		if len(g.Harnesses) > 0 && !slices.Contains(g.Harnesses, r.harness.ID) {
			out.mode = config.ModeOff
			return out, nil
		}
	}
	if ok {
		if g.TimeoutS > 0 && im.window() == 0 {
			out.window = time.Duration(g.TimeoutS) * time.Second
		}
		if indexed {
			if g.Module != "" {
				if im.Module != "" && im.Module != g.Module {
					return out, fmt.Errorf("module mismatch for %s", g.ID)
				}
				out.index.Module = g.Module
			}
			if order, placed := g.Order[group]; placed {
				if im.Order != nil && *im.Order != order {
					return out, fmt.Errorf("order mismatch for %s", g.ID)
				}
				out.index.Order = &order
			}
		}
		out.guard, out.legacyKey, out.tier, out.role = g.ID, g.LegacyKey, g.Tier, g.Role
		out.mustRun = out.mustRun || g.MustRun
		if config.ReadsOwnMode(g.Script) {
			out.mode = r.resolver.Guard(g.ID).Value
		}
	}
	if out.guard == "" {
		out.guard = strings.TrimSuffix(base, filepath.Ext(base))
	}
	return out, nil
}

// Reject a damaged chain before any member can produce side effects.
func (r *run) preflight(groups []Group) ([][]member, error) {
	indexed := len(r.opts.Chain) == 0
	seen := map[string]string{}
	planned := make([][]member, len(groups))
	for i, g := range groups {
		last := -1
		for _, im := range g.Members {
			m, err := r.member(im, g.ID, indexed)
			if err != nil {
				return nil, err
			}
			// The registry's timeoutS is the hook entry's budget. A chain
			// member without its own timeout keeps the per-member window.
			if im.window() == 0 && (!indexed || len(g.Members) > 1) {
				m.window = 0
			}
			m.lone = indexed && len(g.Members) == 1 && m.base != chain.ReadinessGuard
			if indexed {
				row, _ := r.resolver.GuardByID(im.Guard)
				if !row.Wired(g.ID) {
					return nil, fmt.Errorf("group mismatch for %s", im.Guard)
				}
				if m.index.Order != nil {
					if *m.index.Order <= last {
						return nil, fmt.Errorf("invalid registry order in %s", g.ID)
					}
					last = *m.index.Order
				}
			}
			if r.scope.state == unbound && m.tier != config.TierHard {
				continue
			}
			if m.mode == config.ModeOff || (m.tier == config.TierWorkflow && !r.resolver.ModuleOn(m.index.Module)) || (r.inertOnly && !neverSkip[m.base]) {
				continue
			}
			st, err := os.Stat(m.script)
			if errors.Is(err, os.ErrNotExist) && removedChecks[m.base] && filepath.Base(filepath.Dir(m.script)) == "hooks" {
				continue
			}
			if err != nil || !st.Mode().IsRegular() {
				return nil, fmt.Errorf("chain member not found: %s", m.script)
			}
			key := m.script
			if resolved, err := filepath.EvalSymlinks(m.script); err == nil {
				key = resolved
			}
			if prev, dup := seen[key]; dup {
				return nil, fmt.Errorf("duplicate chain member %s (groups %s and %s)", m.script, prev, g.ID)
			}
			seen[key] = g.ID
			planned[i] = append(planned[i], m)
		}
	}
	return planned, nil
}

const roleWatchdog = "watchdog"

func (m member) cannotRun(why string, crashOrStarve bool) (deny bool, text string) {
	text = fmt.Sprintf("himmel: %s %s", m.base, why)
	if m.role == roleWatchdog && !m.mustRun {
		return false, text + "; a watchdog that cannot run warns"
	}
	if m.tier != config.TierWorkflow {
		return true, text + "; a hard guard that cannot run denies"
	}
	if m.mustRun && crashOrStarve {
		return true, text + "; a must-run guard that cannot run denies"
	}
	return false, text + "; a workflow guard that cannot run warns"
}

func (r *run) runGroup(g Group, members []member) (res groupResult) {
	res.id = g.ID
	defer func() {
		if p := recover(); p != nil {
			res = groupResult{id: g.ID, deny: true, reasons: []string{fmt.Sprintf("himmel: group %s crashed (%v); failing closed", g.ID, p)}}
		}
	}()
	if r.opts.GroupHook != nil {
		r.opts.GroupHook(g.ID)
	}
	budget := envDuration(r.opts.Env, "RUN_HOOK_CHAIN_BUDGET_MS", defaultChainBudget)
	if g.BudgetMS > 0 {
		budget = time.Duration(g.BudgetMS) * time.Millisecond
	}
	groupDeadline := time.Now().Add(budget)
	if len(members) == 1 && members[0].lone && g.BudgetMS == 0 {
		groupDeadline = r.entryDeadline()
	}
	for i := range members {
		m := members[i]
		res.logs = append(res.logs, telemetry.Member{Name: m.base, Outcome: "s", Reason: "trigger"})
		if !m.index.triggered(r.call) {
			continue
		}
		start := time.Now()
		warnings := len(res.warnings)
		stderr := len(res.stderr)
		stop := r.runMember(m, groupDeadline, &res)
		row := &res.logs[len(res.logs)-1]
		row.Millis = time.Since(start).Milliseconds()
		switch {
		case res.deny:
			row.Outcome = "d"
			row.Reason = res.reasons[len(res.reasons)-1]
		case len(res.warnings) > warnings:
			row.Reason = res.warnings[warnings]
			if strings.Contains(row.Reason, "would deny (warn mode)") {
				row.Outcome = "w"
			}
		case len(res.stderr) > stderr && strings.Contains(res.stderr[stderr], "was NOT run"):
			row.Reason = res.stderr[stderr]
		default:
			row.Outcome = "a"
			row.Reason = ""
		}
		if stop {
			return res
		}
	}
	return res
}

func (r *run) verifyMember(script string) integrity.Verdict {
	r.checkerMu.Lock()
	defer r.checkerMu.Unlock()
	return r.checker.VerifyMember(script)
}

func (res *groupResult) fail(deny bool, text string) bool {
	if deny {
		res.deny = true
		res.reasons = append(res.reasons, text)
		return true
	}
	res.warnings = append(res.warnings, text)
	return false
}

func (r *run) memberIntegrityFailure(m member, v integrity.Verdict, res *groupResult) bool {
	skip, text := r.integrityException(m.script, v)
	if skip {
		res.stderr = append(res.stderr, text)
		if m.base == filepath.Base(watchdogRel) && takeOnce(r.checker.Dir, r.call.Session, "watchdog-skip-notified") {
			res.emitters = append(res.emitters, emitter{source: "hook-integrity", output: map[string]any{"systemMessage": text}})
		}
		return false
	}
	msg := integrity.Message(m.script, v)
	if IsBlocking(r.event) {
		if text != "" {
			res.stderr = append(res.stderr, text)
		}
		return res.fail(true, msg+r.closingLine(v))
	}
	recorded := r.recordFailure(msg + integrity.ClosingLine(v, integrity.EveryCall))
	res.warnings = append(res.warnings, fmt.Sprintf("himmel: %s was NOT run on %s (%s). %s", m.base, r.event, v.Reason, recorded))
	return false
}

func (r *run) bound(m member, groupDeadline time.Time) time.Duration {
	window := m.window
	now := time.Now()
	if m.index.TimeoutMS > 0 {
		return min(window, r.entryDeadline().Sub(now))
	}
	switch {
	case window == 0 && m.lone:
		window = r.entryDeadline().Sub(now)
	case window == 0:
		window = memberWindow(r.opts.Env, len(r.call.Member))
	}
	if m.mustRun && r.declared {
		r.deadlineMu.Lock()
		r.deadline = r.declaredDeadline
		r.deadlineMu.Unlock()
		return min(max(window, minMemberTimeout)*declaredStretch, r.declaredDeadline.Sub(now))
	}
	entry := r.entryDeadline().Sub(now)
	if m.mustRun {
		return min(max(window, minMemberTimeout), entry)
	}
	return min(max(minMemberTimeout, min(window, groupDeadline.Sub(now))), entry)
}

// runMember runs one check on verifyChain's verdict, and compares it again when
// a file of it has changed since, as after an earlier check's write.
func (r *run) runMember(m member, groupDeadline time.Time, res *groupResult) (stop bool) {
	v := m.verified
	if _, same := integrity.Unchanged(v.Files); !v.OK || !same {
		v = r.verifyMember(m.script)
	}
	if !v.OK {
		return r.memberIntegrityFailure(m, v, res)
	}
	bound := r.bound(m, groupDeadline)
	if bound <= 0 || bound < minMemberTimeout && m.index.TimeoutMS == 0 {
		return res.fail(m.cannotRun("was left no safe window before the entry deadline", true))
	}
	res.logs[len(res.logs)-1].Budget = bound.Milliseconds()
	// The guard runs from the checkout, so every file it reaches by its own
	// location is there. A verified file replaced meanwhile refuses below.
	out := chain.Run(r.ctx, r.bash, m.script, r.call.Member, memberEnv(r.env, m), bound)
	if changed, ok := integrity.Unchanged(v.Files); !ok {
		v.OK, v.Reason = false, "unwalkable: "+changed+" changed while the guard ran"
		return r.memberIntegrityFailure(m, v, res)
	}
	warns := m.tier == config.TierWorkflow && m.mode == config.ModeWarn
	if out.EndKind != "" && (r.opts.Lifecycle || warns) {
		out.Kind, out.Reason = out.EndKind, out.EndReason
	}
	if r.opts.Lifecycle {
		if out.Stderr != "" {
			res.stderr = append(res.stderr, out.Stderr)
		}
		if out.Kind == chain.Timeout || out.Kind == chain.Spawn || out.Kind == chain.Crash {
			res.warnings = append(res.warnings, m.base+" skipped: "+out.Reason)
		} else if out.Stdout != "" {
			res.lifecycle = append(res.lifecycle, strings.TrimSuffix(out.Stdout, "\n")+"\n")
		}
		return false
	}
	switch out.Kind {
	case chain.Deny:
		reason := out.Reason
		if reason == "" {
			reason = "himmel: " + m.base + " denied"
		}
		if warns {
			res.warnings = append(res.warnings, fmt.Sprintf("himmel: %s would deny (warn mode): %s", m.guard, firstLine(reason)))
			return false
		}
		return res.fail(true, reason)
	case chain.Allow:
		if out.Output != nil {
			res.emitters = append(res.emitters, emitter{source: m.base, output: out.Output})
		} else if strings.TrimSpace(out.Stdout) != "" {
			res.stderr = append(res.stderr, out.Stdout)
		}
		if out.Stderr != "" {
			res.stderr = append(res.stderr, out.Stderr)
		}
		return false
	case chain.Error:
		why := "exited " + out.Reason + " instead of deciding"
		if line := firstLine(out.Stderr); line != "" {
			why += ": " + line
		}
		if out.Stderr != "" {
			res.stderr = append(res.stderr, out.Stderr)
		}
		return res.fail(m.cannotRun(why, m.mustRun || m.tier != config.TierWorkflow))
	case chain.Crash:
		return res.fail(true, "himmel: "+m.base+" crashed ("+out.Reason+") instead of deciding; denied")
	case chain.Timeout:
		return res.fail(m.cannotRun(fmt.Sprintf("did not evaluate this call within its %dms window (%s)", bound.Milliseconds(), out.Reason), true))
	default:
		return res.fail(true, "himmel: "+m.base+" could not be started under "+r.bash+" ("+out.Reason+"); denied")
	}
}

func firstLine(s string) string {
	for l := range strings.SplitSeq(s, "\n") {
		if t := strings.TrimSpace(l); t != "" {
			return t
		}
	}
	return ""
}

// Across groups, deny takes precedence over ask, then allow.
func (r *run) merge(results []groupResult) Decision {
	var stderr strings.Builder
	var reasons, warnings []string
	var emitters []emitter
	deny := false
	for i := range results {
		g := &results[i]
		for _, s := range g.stderr {
			stderr.WriteString(s)
			if !strings.HasSuffix(s, "\n") {
				stderr.WriteByte('\n')
			}
		}
		if g.deny {
			deny = true
			reasons = append(reasons, g.reasons...)
		}
		warnings = append(warnings, g.warnings...)
		emitters = append(emitters, g.emitters...)
	}
	for _, w := range warnings {
		stderr.WriteString(w + "\n")
	}
	if deny {
		reason := strings.Join(reasons, " | ")
		stderr.WriteString(reason + "\n")
		return Decision{Deny: true, Stdout: encode(r.dialect.deny(r.event, reason)), Stderr: stderr.String()}
	}
	if r.opts.Lifecycle {
		var out strings.Builder
		for i := range results {
			for _, line := range results[i].lifecycle {
				out.WriteString(line)
			}
		}
		return Decision{Stdout: []byte(out.String()), Stderr: stderr.String()}
	}
	if len(emitters) == 1 && len(warnings) == 0 {
		return r.allow(emitters[0].output, &stderr)
	}
	merged := mergeOutputs(emitters, warnings, func(key, source string) {
		fmt.Fprintf(&stderr, "himmel: dropping unmergeable key %s from %s\n", key, source)
	})
	return r.allow(merged, &stderr)
}

// An unsupported ask must never become implicit approval.
func (r *run) allow(merged map[string]any, stderr *strings.Builder) Decision {
	if !r.dialect.asks && asksApproval(merged) {
		reason := "himmel: a guard asks for approval, which " + r.harness.ID + " cannot ask; refusing"
		if h, ok := merged["hookSpecificOutput"].(map[string]any); ok {
			if why, _ := h["permissionDecisionReason"].(string); why != "" {
				reason += ": " + why
			}
		}
		stderr.WriteString(reason + "\n")
		return Decision{Deny: true, Stdout: encode(r.dialect.deny(r.event, reason)), Stderr: stderr.String()}
	}
	event := telemetry.Event{}
	if asksApproval(merged) {
		event.Verdict = "ask"
	}
	return Decision{Event: event, Stdout: encode(r.dialect.allow(r.event, merged)), Stderr: stderr.String()}
}

func asksApproval(out map[string]any) bool {
	h, _ := out["hookSpecificOutput"].(map[string]any)
	return h != nil && h["permissionDecision"] == "ask"
}
