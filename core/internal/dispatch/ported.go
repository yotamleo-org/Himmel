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
	maincheckout "himmel/core/internal/guards/block-write-into-main-checkout"
	livesettings "himmel/core/internal/guards/blockeditlivesettings"
	"himmel/core/internal/integrity"
	"himmel/core/internal/shell"
)

const auditRel = "scripts/lib/config-audit.sh"

// port is a check that answers in Go while its bash file and every file that
// one reads are those it was compared with.
type port struct {
	answer func(in guards.Input, bash string) (guards.Decision, error)
	files  []guards.PortedFile
}

// ports is the one table; its files come from the list that guards.Ported reads.
var ports = portsOf(map[string]func(guards.Input, string) (guards.Decision, error){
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

func portsOf(checks map[string]func(guards.Input, string) (guards.Decision, error)) map[string]port {
	files, _ := guards.Ported()
	table := map[string]port{}
	for name, answer := range checks {
		if len(files[name]) > 0 {
			table[name] = port{answer, files[name]}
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
// or guards.ErrNoAnswer. Nothing the check started runs on by then.
func (r *run) answerInGo(m *member, bound time.Duration) (out chain.Result, files []integrity.Identity, answered bool) {
	p, ok := ports[m.base]
	if !ok {
		return out, nil, false
	}
	if bytes.Contains(r.call.Member, []byte(`\u0000`)) || bytes.IndexByte(r.call.Member, 0) >= 0 {
		countPorted(r.opts.Env, m.base, handedToBash)
		return out, nil, false
	}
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
	in := guards.Input{Payload: r.call.Member, Env: memberEnv(r.env, *m), Dir: dir, Root: r.opts.Project, Script: m.script, Output: helpers.Output}
	done := make(chan inGo, 1)
	go func() {
		var a inGo
		defer func() {
			a.crash = recover()
			done <- a
		}()
		a.decision, a.err = p.answer(in, r.bash)
	}()
	timer := time.NewTimer(bound)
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
			r.auditDenied(in, m.base, *row, start.Add(bound))
		}
	}
	countPorted(r.opts.Env, m.base, answeredInGo)
	out = chain.Answered(m.base, status, "", a.decision.Message)
	out.Elapsed = time.Since(start)
	return out, files, true
}

// auditDenied writes the refusal's row with the script that the check's bash
// file calls for it. A row that can't be written changes nothing.
func (r *run) auditDenied(in guards.Input, base string, row guards.Attempt, stop time.Time) {
	cmd := exec.Command(r.bash, filepath.Join(r.opts.Project, auditRel), "denied", row.File, row.Action,
		"--script", base, "--pid", strconv.Itoa(os.Getpid()))
	cmd.Env = append(slices.Clip(in.Env), "CLAUDE_SESSION_ID="+row.Session)
	var helper chain.Helpers
	timer := time.AfterFunc(time.Until(stop), helper.Stop)
	defer timer.Stop()
	_, _ = helper.Output(cmd)
}
