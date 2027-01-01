package dispatch

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"time"

	"himmel/core/internal/chain"
	"himmel/core/internal/guards"
	threadresolve "himmel/core/internal/guards/allow-thread-resolve"
	approvalgrant "himmel/core/internal/guards/approval-grant-check"
	autoapprove "himmel/core/internal/guards/auto-approve-safe-bash"
	banklift "himmel/core/internal/guards/block-bank-lift-writes"
	barequery "himmel/core/internal/guards/block-bare-qmd-query"
	envprefix "himmel/core/internal/guards/block-chokepoint-env-prefix"
	destructive "himmel/core/internal/guards/block-destructive-commands"
	dockerprivesc "himmel/core/internal/guards/block-docker-privesc"
	gitstash "himmel/core/internal/guards/block-git-stash"
	infradestroy "himmel/core/internal/guards/block-infra-destroy"
	readsecrets "himmel/core/internal/guards/block-read-secrets"
	rogueschedule "himmel/core/internal/guards/block-rogue-claude-schedule"
	tailpipe "himmel/core/internal/guards/block-tail-pipe-on-gates"
	wholedisk "himmel/core/internal/guards/block-whole-disk-search"
	maincheckout "himmel/core/internal/guards/block-write-into-main-checkout"
	livesettings "himmel/core/internal/guards/blockeditlivesettings"
	tokenoutput "himmel/core/internal/guards/detect-token-in-output"
	identicalretry "himmel/core/internal/guards/guard-identical-denied-retry"
	mergecompound "himmel/core/internal/guards/guard-merge-compound"
	prliteral "himmel/core/internal/guards/guard-pr-check-literal"
	phimark "himmel/core/internal/guards/phi-read-mark"
	quietrun "himmel/core/internal/guards/require-quiet-run"
	"himmel/core/internal/integrity"
	"himmel/core/internal/shell"
)

const (
	auditRel    = "scripts/lib/config-audit.sh"
	auditLibRel = "scripts/lib/load-dotenv.sh"
)

// port is a check that answers in Go while its bash file and every file that
// one reads are those it was compared with.
type port struct {
	answer func(in guards.Input, bash string) (guards.Decision, error)
	files  []guards.PortedFile
	// trigger is the one index trigger that was compared with the bash file.
	// No check has one yet, so none is left out.
	trigger *When
}

// ports is the one table; its files come from the list that guards.Ported reads.
var ports = portsOf(map[string]func(guards.Input, string) (guards.Decision, error){
	"allow-thread-resolve.sh": plain(threadresolve.Check),
	"approval-grant-check.sh": plain(approvalgrant.Check),
	"auto-approve-safe-bash.sh": func(in guards.Input, _ string) (guards.Decision, error) {
		a, err := autoapprove.Check(in)
		return guards.Decision{Stdout: a.Stdout}, err
	},
	"block-bank-lift-writes.sh":      plain(banklift.Check),
	"block-bare-qmd-query.sh":        plain(barequery.Check),
	"block-chokepoint-env-prefix.sh": plain(envprefix.Check),
	"block-destructive-commands.sh":  plain(destructive.Check),
	"block-docker-privesc.sh":        plain(dockerprivesc.Check),
	"block-git-stash.sh":             plain(gitstash.Check),
	"block-infra-destroy.sh":         plain(infradestroy.Check),
	"phi-read-mark.sh":               plain(phimark.Check),
	"block-read-secrets.sh":          plain(readsecrets.Check),
	"block-rogue-claude-schedule.sh": plain(rogueschedule.Check),
	"block-whole-disk-search.sh":     plain(wholedisk.Check),
	"block-tail-pipe-on-gates.sh":    plain(tailpipe.Check),
	"detect-token-in-output.sh":      plain(tokenoutput.Check),
	"guard-merge-compound.sh":        plain(mergecompound.Check),
	"guard-pr-check-literal.sh":      plain(prliteral.Check),
	"require-quiet-run.sh":           plain(quietrun.Check),

	"guard-identical-denied-retry.sh": plain(identicalretry.Check),

	"block-edit-live-settings.sh": func(in guards.Input, _ string) (guards.Decision, error) {
		if shell.LocaleFrom(in.Env).Unsure(string(in.Payload)) {
			return guards.Decision{}, guards.ErrNoAnswer
		}
		return livesettings.Check(in, filepath.Dir(in.Script))
	},
	"block-write-into-main-checkout.sh": func(in guards.Input, _ string) (guards.Decision, error) {
		res, err := maincheckout.Check(maincheckout.Input{JSON: in.Payload, Env: in.Env, Dir: in.Dir, Scripts: filepath.Dir(in.Script), Output: in.Output})
		return guards.Decision{Refuse: res.Refuse, Message: res.Message}, err
	},
})

// plain is a check that has no use for the path of the Bash that would run its file.
func plain(check func(guards.Input) (guards.Decision, error)) func(guards.Input, string) (guards.Decision, error) {
	return func(in guards.Input, _ string) (guards.Decision, error) { return check(in) }
}

func portsOf(checks map[string]func(guards.Input, string) (guards.Decision, error)) map[string]port {
	files, _ := guards.Ported()
	table := map[string]port{}
	for name, answer := range checks {
		if len(files[name]) > 0 {
			table[name] = port{answer: answer, files: files[name]}
		}
	}
	return table
}

type inGo struct {
	decision guards.Decision
	err      error
	crash    any
}

// answerInGo asks the Go check in place of its bash file. It answers false
// when the bash file has to run: no port, a file that is not the compared one,
// or guards.ErrNoAnswer. Nothing the check started runs on by then. The
// member's time also pays for comparing its files.
func (r *run) answerInGo(m *member, bound time.Duration) (out chain.Result, files []integrity.Identity, answered bool) {
	p, ok := ports[m.base]
	if !ok {
		return out, nil, false
	}
	if bytes.Contains(r.call.Member, []byte(`\u0000`)) || bytes.IndexByte(r.call.Member, 0) >= 0 {
		countPorted(r.opts.Env, m.base, handedToBash)
		return out, nil, false
	}
	stop := time.Now().Add(bound)
	for _, f := range p.files {
		id, same := r.record.Same(f.Path, f.Blob)
		if !same {
			countPorted(r.opts.Env, m.base, handedToBash)
			return out, nil, false
		}
		files = append(files, id)
	}
	start := time.Now()
	crashed := func(why any) (chain.Result, []integrity.Identity, bool) {
		return chain.Result{Kind: chain.Crash, Reason: fmt.Sprintf("in Go: %v", why), Elapsed: time.Since(start)}, files, true
	}
	dir, err := os.Getwd()
	if err != nil {
		return crashed(err)
	}
	var helpers chain.Helpers
	defer helpers.Stop()
	in := guards.Input{Payload: r.call.Member, Env: memberEnv(r.env, *m), Dir: dir, Root: r.opts.Project, Script: m.script, Output: helpers.Output, Shared: &r.shared}
	done := make(chan inGo, 1)
	go func() {
		var a inGo
		defer func() {
			a.crash = recover()
			done <- a
		}()
		a.decision, a.err = p.answer(in, r.bash)
	}()
	timer := time.NewTimer(time.Until(stop))
	defer timer.Stop()
	var a inGo
	select {
	case a = <-done:
	case <-timer.C:
		return chain.Result{Kind: chain.Timeout, Reason: "ETIMEDOUT", Elapsed: time.Since(start)}, files, true
	}
	if errors.Is(a.err, guards.ErrNoAnswer) {
		countPorted(r.opts.Env, m.base, handedToBash)
		return out, files, false
	}
	var fault guards.Fault
	switch {
	case a.crash != nil:
		return crashed(a.crash)
	case errors.As(a.err, &fault), a.err != nil && !a.decision.Refuse:
		return crashed(a.err)
	case a.decision.Refuse && a.decision.Message == "":
		return crashed("a refusal without a word")
	}
	status := 0
	if a.decision.Refuse {
		status = 2
		if row := a.decision.Attempt; row != nil {
			r.auditDenied(in, m.base, *row, stop)
		}
	}
	countPorted(r.opts.Env, m.base, answeredInGo)
	out = chain.Answered(m.base, status, a.decision.Stdout, a.decision.Message)
	out.Elapsed = time.Since(start)
	return out, files, true
}

// auditDenied writes the refusal's row with the script that the check's bash
// file calls for it, unless the session record does not vouch for that script
// and what it reads. A row that can't be written changes nothing.
func (r *run) auditDenied(in guards.Input, base string, row guards.Attempt, stop time.Time) {
	if r.record.VerifyPresent(auditRel, auditLibRel) != nil {
		return
	}
	cmd := exec.Command(r.bash, filepath.Join(r.opts.Project, auditRel), "denied", row.File, row.Action,
		"--script", base, "--pid", strconv.Itoa(os.Getpid()))
	cmd.Env = append(slices.Clip(in.Env), "CLAUDE_SESSION_ID="+row.Session)
	var helper chain.Helpers
	timer := time.AfterFunc(time.Until(stop), helper.Stop)
	defer timer.Stop()
	_, _ = helper.Output(cmd)
}
