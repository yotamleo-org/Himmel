// Package maincheckout answers like scripts/hooks/block-write-into-main-checkout.sh.
package maincheckout

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

// Input is one call of the check.
type Input struct {
	JSON    []byte
	Env     []string
	Dir     string
	Scripts string
	Sourced bool
	// Output, when it is set, runs the programs that the check starts.
	Output func(*exec.Cmd) ([]byte, error)
}

// Result is the answer: Message is what the script writes when it refuses.
type Result struct {
	Refuse  bool
	Message string
}

type guard struct {
	env      []string
	dir, pwd string
	scripts  string
	sourced  bool
	output   func(*exec.Cmd) ([]byte, error)
	utf8     bool
	collates bool

	tool, cmd, cwd         string
	home                   string
	homeTaint, cdpathTaint bool
	engine                 string
	origDynamic, origOneCd bool
	luna                   *string
	chroot                 string
	branches               map[string]branch
	verdicts               map[string]verdict
	encodeLines            bool
	place                  place
	gitSub                 string
	gitRun                 *gitState
	interpQuoted           bool
	interpRaw              string
	interpLib              bool
}

type denial struct{ message string }

type handBack struct{}

// ErrNoAnswer says that only the script can answer the call.
var ErrNoAnswer = fmt.Errorf("block-write-into-main-checkout: %w", guards.ErrNoAnswer)

var localeName = regexp.MustCompile(`^(C|POSIX|(C|[a-z]{2,3}_[A-Z]{2})(\.[A-Za-z0-9-]+)?(@[a-z]+)?)$`)

var firstTools = []string{"dirname", "jq", "git", "cat"}

var (
	archiveWord = regexp.MustCompile(`(^|[^a-z0-9_-])(tar|gtar|bsdtar|cpio|bsdcpio|unzip)([^a-z0-9_-]|$)`)
	wordBreakup = strings.NewReplacer("\\\r\n", "", "\\\n", "", `\`, "", `'`, "", `"`, "")
)

/** mayUnpack: the script reads an archive program's options its own way, which is not ported: it alone answers. */
func mayUnpack(cmd string) bool {
	return strings.Contains(cmd, "$'") && strings.Contains(cmd, `\`) || archiveWord.MatchString(strings.ToLower(wordBreakup.Replace(cmd)))
}

// Check gives the script's answer for one hook input. An error comes with a
// refusal without a message.
func Check(in Input) (res Result, err error) {
	defer func() {
		switch r := recover().(type) {
		case nil:
		case denial:
			res = Result{Refuse: true, Message: r.message}
		case handBack:
			res, err = Result{Refuse: true}, ErrNoAnswer
		default:
			res = Result{Refuse: true}
			err = fmt.Errorf("block-write-into-main-checkout: %v", r)
		}
	}()
	g := &guard{
		env:      in.Env,
		dir:      in.Dir,
		scripts:  in.Scripts,
		sourced:  in.Sourced,
		output:   in.Output,
		branches: map[string]branch{},
		verdicts: map[string]verdict{},
	}
	for _, name := range firstTools {
		if g.lookPath(name) == "" {
			return Result{Refuse: true}, ErrNoAnswer
		}
	}
	if bytes.IndexByte(in.JSON, 0) >= 0 || bytes.Contains(in.JSON, []byte(`\u0000`)) || shell.LocaleFrom(in.Env).Unsure(string(in.JSON)) {
		return Result{Refuse: true}, ErrNoAnswer
	}
	for _, name := range []string{"LC_ALL", "LC_CTYPE", "LC_COLLATE"} {
		if v := g.getenv(name); runtime.GOOS != "darwin" && v != "" && !localeName.MatchString(v) {
			return Result{Refuse: true}, ErrNoAnswer
		}
	}
	g.home = g.getenv("HOME")
	g.pwd = g.workingDir()
	g.locale()
	if !g.read(in.JSON) {
		return Result{}, nil
	}
	if mayUnpack(g.cmd) {
		return Result{Refuse: true}, ErrNoAnswer
	}
	g.run1()
	return Result{}, nil
}

func (g *guard) lookupEnv(name string) (string, bool) {
	for i := len(g.env) - 1; i >= 0; i-- {
		if v, ok := strings.CutPrefix(g.env[i], name+"="); ok {
			return v, true
		}
	}
	return "", false
}

func (g *guard) getenv(name string) string {
	v, _ := g.lookupEnv(name)
	return v
}

func (g *guard) workingDir() string {
	if p := g.getenv("PWD"); strings.HasPrefix(p, "/") && filepath.Clean(p) == p {
		a, errA := os.Stat(p)
		b, errB := os.Stat(g.dir)
		if errA == nil && errB == nil && os.SameFile(a, b) {
			return p
		}
	}
	if real, err := filepath.EvalSymlinks(g.dir); err == nil {
		return real
	}
	return g.dir
}

func (g *guard) locale() {
	pick := func(category string) string {
		for _, name := range []string{"LC_ALL", category, "LANG"} {
			if v := g.getenv(name); v != "" {
				return v
			}
		}
		return "C"
	}
	known := func(name string) bool {
		if runtime.GOOS != "darwin" {
			return true
		}
		return !strings.Contains(name, "/") && g.isDir("/usr/share/locale/"+name)
	}
	kind := pick("LC_CTYPE")
	upper := strings.ToUpper(kind)
	g.utf8 = (strings.HasSuffix(upper, "UTF-8") || strings.HasSuffix(upper, "UTF8")) && known(kind)
	order := pick("LC_COLLATE")
	g.collates = g.utf8 && order != "C" && order != "POSIX" && !strings.HasPrefix(order, "C.") && known(order)
}

func (g *guard) refuse(message string) { panic(denial{message}) }

func (g *guard) workerSession() bool {
	return g.getenv("HIMMEL_CONSOLE_LEG") == "1" &&
		strings.HasPrefix(g.getenv("HIMMEL_HOLD_DOC"), "/") &&
		holdKeyPat.Match(shell.Locale{}, g.getenv("HIMMEL_HOLD_KEY"))
}

var unescapeReason = strings.NewReplacer(`\\`, `\`, `\$`, `$`)

func (g *guard) deny(kind, raw, resolved, root string) {
	var b strings.Builder
	line := func(parts ...string) {
		for _, p := range parts {
			b.WriteString(p)
		}
		b.WriteByte('\n')
	}
	line("⛔ block-write-into-main-checkout: refusing a write-shaped command — ", unescapeReason.Replace(denyReasons[kind]), ".")
	line("    (command: ", g.cmd, ")")
	line("    (target token: ", raw, ")")
	line("    (resolved target: ", resolved, ")")
	if root != "" {
		line("    (repo: ", root, ")")
	}
	if g.gitSub != "" {
		line("    (git subcommand: ", g.gitSub, " — ", gitAllowedText)
	}
	b.WriteString(featureText)
	if g.workerSession() {
		b.WriteString(workerText)
	} else if root != "" {
		line(`      - touch "`, root, `/.single-writer" if this repo commits to main by design, or`)
	}
	b.WriteString(bypassText)
	if retrySet.has(kind) {
		b.WriteString(retryText)
		if strings.Contains(g.gitSub, "(xargs ") {
			b.WriteString(xargsText)
		}
	}
	g.refuse(b.String())
}

func exotic(t string) bool {
	for i := 0; i < len(t); i++ {
		if c := t[i]; (c < ' ' || c > '~') && c != '\t' && c != '\n' {
			return true
		}
	}
	return false
}

func oneCdWord(t string) bool {
	if exotic(t) {
		return false
	}
	t = drop(t, `'"\{},[]`)
	n := 0
	for {
		m := oneCdPat.Find(shell.Locale{}, t)
		if m == nil {
			return n == 1
		}
		if n++; n > 1 {
			return false
		}
		t = after(t, m[0])
	}
}

func (g *guard) taints() {
	assigns := func(t string) bool { return g.matches(homeAssignPat, t) }
	switch {
	case assigns(g.cmd):
		g.homeTaint = true
	case (strings.Contains(g.cmd, "OME") || strings.Contains(g.cmd, "$'")) && assigns(g.unquoted(g.cmd)):
		g.homeTaint = true
	default:
		g.homeTaint = g.matches(homeSplitPat, g.cmd)
	}
	g.cdpathTaint = g.getenv("CDPATH") != "" || strings.Contains(g.cmd, "CDPATH") ||
		anyOf(g.cmd, `"'\`) && strings.Contains(g.unquote(g.cmd), "CDPATH")
}

func (g *guard) run1() {
	if anyOf(g.cmd, "\x01\x02\x03\x04\x05\x06\x0e") {
		g.deny("marker-byte", "(raw control byte in command)", "", "")
	}
	g.taints()
	g.engine = g.getenv("BWIMC_ENGINE")
	if g.engine == "" {
		g.engine = "regex"
	}
	if !oneOf(g.engine, "regex", "ast", "both") {
		g.deny("ast-unresolved", "BWIMC_ENGINE="+g.engine, "(not regex, ast or both)", "")
	}
	if g.sourced || g.tool != "Bash" {
		g.engine = "regex"
	}
	g.origDynamic = dynamic(g.cmd) || strings.Contains(g.cmd, "<<") || exotic(g.cmd)
	g.origOneCd = oneCdWord(g.cmd)
	if (g.tool == "" || g.tool == "Bash") && g.guestExecOnly() {
		return
	}
	if g.engine != "regex" {
		g.astRun(g.cmd, astState{cwds: []string{g.cwd}}, 0)
	}
	for _, r := range g.readings() {
		g.encodeLines = r.encodeLines
		g.place = place{cwd: g.cwd, pure: true, first: true}
		if g.engine != "ast" {
			g.scanRedirects(r.text)
		}
		g.gitArm(joinLines(r.text))
		g.place = place{cwd: g.cwd, pure: true, first: true}
		if g.engine != "ast" {
			g.verbArm(r.text)
		}
		g.chroot = ""
	}
}
