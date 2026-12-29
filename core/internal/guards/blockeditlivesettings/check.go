// Package blockeditlivesettings answers like scripts/hooks/block-edit-live-settings.sh.
// Each function of the script has one function here, in the same order of tests.
package blockeditlivesettings

import (
	"os"
	"path/filepath"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const (
	name       = "block-edit-live-settings: "
	bash       = "Bash"
	powerShell = "PowerShell"
)

type guard struct {
	input   guards.Input
	scripts string
	caller  shell.Locale
	loc     shell.Locale
	tools   shell.Locale
	home    string
	said    strings.Builder

	tool, cmd, cwd string
	canonMode      string
	canonRuns      bool
	tally          *tally

	fence fences
	repo  repository
	git   gitMemory
	agy   agyState
	own   *string

	command
}

type answer struct{ refuse bool }

func (g *guard) allow()                            { panic(answer{false}) }
func (g *guard) refuse()                           { panic(answer{true}) }
func (g *guard) say(parts ...string)               { g.said.WriteString(strings.Join(parts, "")) }
func (g *guard) env(name string) string            { v, _ := shell.Lookup(g.input.Env, name); return v }
func (g *guard) match(p *shell.ERE, s string) bool { return p.Match(g.loc, s) }
func (g *guard) find(p *shell.ERE, s string) []string {
	return p.Find(g.loc, s)
}

// plain puts the "C" locale in force until the returned function runs, as
// `local LC_ALL=C` does for a function and all it calls. Programs see that
// only when LC_ALL was exported before.
func (g *guard) plain() func() {
	loc, tools := g.loc, g.tools
	g.loc = shell.Locale{}
	if _, ok := shell.Lookup(g.input.Env, "LC_ALL"); ok {
		g.tools = shell.Locale{}
	}
	return func() { g.loc, g.tools = loc, tools }
}

func (g *guard) bypassed() bool { return g.env("EDIT_LIVE_SETTINGS_OK") == "1" }

// Check gives the script's answer for one hook input. scripts is the folder
// that holds the script. An error comes with a refusal.
func Check(input guards.Input, scripts string) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	g := &guard{input: input, scripts: scripts}
	g.caller = shell.LocaleFrom(input.Env)
	g.loc, g.tools = g.caller, g.caller
	g.home = g.env("HOME")
	return g.run(func() {
		g.needTools()
		payload := strings.ReplaceAll(string(input.Payload), "\x00", "")
		docs, _ := hookjson.Stream(payload)
		g.tool = pick(docs, []string{"tool_name"})
		g.cwd = pick(docs, []string{"tool_input", "cwd"}, []string{"cwd"})
		if g.tool == bash || g.tool == powerShell {
			g.cmd = pick(docs, []string{"tool_input", "command"})
			g.startIn()
			g.judge()
			return
		}
		g.startIn()
		g.judgeFile(pick(docs, []string{"tool_input", "file_path"}, []string{"tool_input", "notebook_path"}, []string{"tool_input", "path"}))
	}), nil
}

func (g *guard) run(body func()) (d guards.Decision) {
	defer func() {
		r := recover()
		a, ok := r.(answer)
		if r != nil && !ok {
			panic(r)
		}
		d = guards.Decision{Refuse: a.refuse, Message: g.said.String()}
	}()
	body()
	return
}

func pick(docs []hookjson.Value, paths ...[]string) string {
	var out []string
	for _, d := range docs {
		for _, p := range paths {
			if v, ok := d.Path(p...); ok && v.Truthy() {
				out = append(out, v.Raw())
				break
			}
		}
	}
	return hookjson.Lines(out...)
}

func (g *guard) has(program string) bool {
	_, err := guards.LookPath(g.input, program)
	return err == nil
}

func (g *guard) needTools() {
	for _, tool := range []string{"jq", "git"} {
		if !g.has(tool) {
			g.say(name, tool, " not on PATH — refusing to evaluate; install ", tool, " or comment the hook in .claude/settings.json\n")
			g.refuse()
		}
	}
	if g.canonMode = g.env("CANON_FORCE"); g.canonMode != "" {
		g.canonRuns = g.canonMode == realpathM
		return
	}
	switch {
	case g.realpathFillsIn():
		g.canonMode = realpathM
	case g.has("python3"):
		g.canonMode = "python3"
	case g.has("python"):
		g.canonMode = "python"
	default:
		g.say(name, noCanonText)
		g.refuse()
	}
}

// startIn falls back to the shell's own $PWD: the inherited one when it names
// the working folder, else the folder's real path.
func (g *guard) startIn() {
	if g.cwd != "" {
		return
	}
	g.cwd = g.input.Dir
	if p := g.env("PWD"); strings.HasPrefix(p, "/") {
		a, errA := os.Stat(p)
		b, errB := os.Stat(g.input.Dir)
		if errA == nil && errB == nil && os.SameFile(a, b) {
			g.cwd = filepath.Clean(p)
			return
		}
	}
	if real, err := filepath.EvalSymlinks(g.input.Dir); err == nil {
		g.cwd = real
	}
}

func (g *guard) judgeFile(target string) {
	if target == "" {
		return
	}
	v := g.checkTarget(target)
	switch v.kind {
	case allowed:
		return
	case unknown:
		g.say(name, "canonicalisation failed for '", target, "' — refusing to evaluate\n")
		g.refuse()
	}
	if g.bypassed() {
		return
	}
	switch v.kind {
	case deniedRegistry:
		g.registryMessage(g.tool, target)
	case deniedAgy:
		g.agyMessage(g.tool, target)
	case deniedT3:
		g.t3Message(g.tool, target)
	case deniedHarness:
		g.harnessMessage(g.tool, target)
	default:
		g.denyMessage(g.tool, target, v.text)
	}
	g.refuse()
}
