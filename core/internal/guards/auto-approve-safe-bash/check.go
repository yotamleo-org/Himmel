// Package autoapprove answers as scripts/hooks/auto-approve-safe-bash.sh.
package autoapprove

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const (
	name        = "auto-approve-safe-bash: "
	maxCommand  = 8192
	denyReason  = "a root-anchored find with no -maxdepth walks the WHOLE disk and can outlive its parent for 20+ minutes in headless/cadence sessions, where the fall-through prompt is unattended. List files with git ls-files, or scope it to a repo-rooted directory: find <dir> ... -maxdepth N. One-run bypass: set FIND_ROOTWALK_OK=1 in the LAUNCHING shell."
	defaultHome = "/nonexistent"
)

type Answer struct{ Stdout string }

type giveUp struct{ why string }

type check struct {
	env []string
	dir string
	cwd string

	phys       string
	cdUnproven bool
	chainPlain bool
	seenNonCd  bool
}

var (
	devNull = []*regexp.Regexp{
		regexp.MustCompile(`&?>>?[\t\n\v\f\r ]*/dev/null([\t\n\v\f\r ]|$)`),
		regexp.MustCompile(`[0-9]*>>?[\t\n\v\f\r ]*/dev/null([\t\n\v\f\r ]|$)`),
		regexp.MustCompile(`[0-9]*>&[0-9]([\t ;|&]|$)`),
	}
	chainDrop = []*regexp.Regexp{
		regexp.MustCompile(`&&`),
		regexp.MustCompile(`[0-9]*>&[0-9-]?`),
		regexp.MustCompile(`&>>?`),
		regexp.MustCompile(`[0-9]*[<>]+`),
	}
	keyword = regexp.MustCompile(`(?m)(^|[;&|\t\n\v\f\r (])(if|then|elif|else|while|until|do|case|select|for)([\t\n\v\f\r ]|$)`)
)

func stop(why string) { panic(giveUp{why}) }

func Check(input guards.Input) (a Answer, err error) {
	var none guards.Decision
	defer guards.Recover(name, &none, &err)
	defer func() {
		switch r := recover().(type) {
		case nil:
		case giveUp:
			a, err = Answer{}, fmt.Errorf("%w: %s", guards.ErrNoAnswer, r.why)
		default:
			panic(r)
		}
	}()
	c := &check{env: input.Env, dir: input.Dir, chainPlain: true}
	return c.answer(input), nil
}

func (c *check) lookup(key string) string {
	v, _ := shell.Lookup(c.env, key)
	return v
}

func (c *check) answer(input guards.Input) Answer {
	script := input.Script
	if script == "" {
		script = input.Root + "/scripts/hooks/auto-approve-safe-bash.sh"
	}
	if _, err := os.ReadFile(filepath.Dir(script) + "/lib/hook-jq.sh"); err != nil {
		stop("library missing")
	}
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return Answer{}
	}
	payload := string(input.Payload)
	if strings.IndexByte(payload, 0) >= 0 || strings.Contains(payload, `\u0000`) {
		stop("zero byte")
	}
	if payload == "" {
		return Answer{}
	}
	tool, cmd, cwd := request(payload)
	if tool != "Bash" {
		return Answer{}
	}
	cmd = strings.TrimRight(cmd, "\n")
	if cmd == "" {
		return Answer{}
	}
	if len(cmd) > maxCommand {
		stop("long command")
	}
	for i := range len(cmd) {
		if b := cmd[i]; b >= 0x7f || (b < 0x20 && b != '\t' && b != '\n') {
			stop("byte outside plain text")
		}
	}
	c.cwd = cwd
	return c.judge(strings.TrimRight(fold(cmd), "\n"))
}

func request(payload string) (tool, cmd, cwd string) {
	docs, err := hookjson.Stream(payload)
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		stop("input shape")
	}
	text := func(v hookjson.Value) string {
		switch v.Kind {
		case hookjson.String:
			return v.Text
		case hookjson.Null, hookjson.False:
			return ""
		case hookjson.True, hookjson.Number, hookjson.Array, hookjson.Object:
		}
		stop("input shape")
		return ""
	}
	doc := docs[0]
	tool = text(doc.Fields["tool_name"])
	switch args := doc.Fields["tool_input"]; args.Kind {
	case hookjson.Object:
		cmd = text(args.Fields["command"])
	case hookjson.Null:
	case hookjson.False, hookjson.True, hookjson.Number, hookjson.String, hookjson.Array:
		stop("input shape")
	}
	if strings.ContainsAny(tool, "\r\n") {
		stop("input shape")
	}
	if v := doc.Fields["cwd"]; v.Kind == hookjson.String {
		if strings.IndexByte(v.Text, 0) >= 0 {
			stop("input shape")
		}
		cwd = strings.TrimRight(v.Text, "\n")
	}
	return tool, cmd, cwd
}

func emit(decision, reason string) Answer {
	quoted := hookjson.Value{Kind: hookjson.String, Text: name + reason}.Dump("")
	return Answer{Stdout: `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"` + decision + `","permissionDecisionReason":` + quoted + "}}\n"}
}

func segments(joined string) []string {
	var out []string
	for seg := range strings.SplitSeq(joined, "\n") {
		if seg = strings.TrimLeft(seg, " \t"); seg != "" {
			out = append(out, seg)
		}
	}
	return out
}

func (c *check) judge(cmd string) Answer {
	switch {
	case strings.HasPrefix(cmd, "bash") && strings.Contains(cmd, "impacted-suites.sh"):
		stop("impacted-suites literal")
	case strings.HasPrefix(cmd, "bash scripts/quiet-run.sh shell-unit -- "):
		stop("shell-unit runner literal")
	case strings.HasPrefix(cmd, "/") && strings.Contains(cmd, "/bun /") && strings.Contains(cmd, "/scripts/peer-bridge/jobs.ts "):
		stop("peer jobs literal")
	}
	scanned, ok := scan(cmd)
	if !ok || strings.Contains(cmd, `$"`) || strings.Contains(cmd, `$'`) {
		return Answer{}
	}
	segs := segments(scanned.segs)
	switch c.lookup("FIND_ROOTWALK_OK") {
	case "1", "true", "yes", "on":
	default:
		for _, seg := range segs {
			if c.rootwalkFind(seg) {
				return emit("deny", denyReason)
			}
		}
	}
	for _, tell := range []string{"$(", "`", "<(", ">(", "system(", "popen(", "exec(", "${(", "$=", "${="} {
		if strings.Contains(cmd, tell) {
			return Answer{}
		}
	}
	mask := scanned.mask
	paren := mask
	for _, drop := range []string{"$((", "$(", "<(", ">("} {
		paren = strings.ReplaceAll(paren, drop, "")
	}
	if strings.Contains(paren, "(") {
		return Answer{}
	}
	for line := range strings.SplitSeq(mask, "\n") {
		for _, re := range devNull {
			line = re.ReplaceAllString(line, " ")
		}
		if strings.Contains(line, ">") {
			return Answer{}
		}
	}
	if scanned.escAmp {
		return Answer{}
	}
	for _, seg := range segs {
		if braceExpands(seg) {
			return Answer{}
		}
	}
	if !strings.ContainsAny(mask, ";|&\n") && len(segs) == 1 && queueLock(segs[0]) {
		stop("queue-lock verb")
	}
	c.startFolder()
	plain := mask
	for _, re := range chainDrop {
		plain = re.ReplaceAllString(plain, "")
	}
	if strings.ContainsAny(strings.TrimRight(plain, "\n"), "|&;\n(){}`$") || keyword.MatchString(mask) {
		c.chainPlain = false
	}
	for _, seg := range segs {
		if !c.safe(seg) {
			return Answer{}
		}
	}
	return emit("allow", cmd)
}

func (c *check) startFolder() {
	if !strings.HasPrefix(c.cwd, "/") {
		real, err := filepath.EvalSymlinks(c.dir)
		if err != nil || !strings.HasPrefix(real, "/") {
			stop("working folder")
		}
		c.cwd = real
	}
	if resolvesToRoot(c.cwd) {
		c.cdUnproven = true
		return
	}
	if real, ok := enter("", c.cwd); ok && real == "/" {
		c.cdUnproven = true
	}
}

func enter(base, path string) (string, bool) {
	if !strings.HasPrefix(path, "/") {
		path = base + "/" + path
	}
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", false
	}
	info, err := os.Stat(real)
	if err != nil || !info.IsDir() || syscall.Access(real, 1) != nil {
		return "", false
	}
	return real, true
}
