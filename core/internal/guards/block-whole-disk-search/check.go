// Package wholedisk answers for commands that cannot walk a huge tree: no
// search or size-walk tool is named, or only ls and grep without an option that
// makes them walk, or nothing in the command and no working folder can be the
// root of a huge tree. Bash decides everything else.
package wholedisk

import (
	"os"
	"path"
	"regexp"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

var searchTool = regexp.MustCompile(`(^|[^A-Za-z0-9_.-])(?i:find|gfind|bfs|fd|fdfind|rg|grep|egrep|fgrep|rgrep|ugrep|ug|du|ls|tree)([^A-Za-z0-9_.-]|$)`)

var (
	plainHome = regexp.MustCompile(`^/[A-Za-z0-9_./-]*[A-Za-z0-9_-]$`)
	pathRun   = regexp.MustCompile(`[A-Za-z0-9_./-]+`)
	walker    = regexp.MustCompile(`(^|[^A-Za-z0-9_.-])(?i:find|gfind|bfs|fd|fdfind|rg|rgrep|ugrep|ug|du|tree)([^A-Za-z0-9_.-]|$)`)
	walkFlag  = regexp.MustCompile(`(^|[^A-Za-z0-9_./-])-(-[rd]|([^-\s]\S*)?[rRd])`)
	glued     = regexp.MustCompile(`(^|[^A-Za-z0-9_./-])-[^\s;&|<>()]+(?i:cd|pushd|find|gfind|bfs|fd|fdfind|rg|rgrep|ugrep|ug|du|tree)([^A-Za-z0-9_.-]|$)`)
	oddOption = regexp.MustCompile("(^|\\s)[\"'\\\\]*([\"'\\\\]-|-[^\\s;&|<>()`\"'\\\\]*[\"'\\\\])")
	tilde     = regexp.MustCompile(`~([^0-9]|$)`)
	knownMove = regexp.MustCompile(`^[ \t](\$[A-Za-z_{]|[A-Za-z0-9_./][A-Za-z0-9_./-]*([^A-Za-z0-9_./<>-]|$))`)
	homeWords = strings.NewReplacer("${HOME}/", "~/", "$HOME/", "~/")
	quotes    = strings.NewReplacer(`"`, "", "'", "", `\`, "")
)

// Check allows what the script surely allows and never refuses.
func Check(input guards.Input) (guards.Decision, error) {
	call, ok := input.Call()
	if !ok || call.Tool != "Bash" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if searchTool.MatchString(command.Text) && !each(command.Text, flat) && !narrow(input, call.Doc, command.Text) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}

func narrow(input guards.Input, doc hookjson.Value, command string) bool {
	home, _ := shell.Lookup(input.Env, "HOME")
	home = strings.TrimSuffix(home, "/")
	if !plainHome.MatchString(home) || path.Clean(home) != home {
		return false
	}
	if depth, _ := shell.Lookup(input.Env, "GUARD_UNWRAP_DEPTH"); depth != "" {
		return false
	}
	folder := doc.Fields["tool_input"].Fields["workdir"]
	if !folder.Truthy() {
		folder = doc.Fields["cwd"]
	}
	if folder.Kind != hookjson.String || !strings.HasPrefix(folder.Text, "/") || strings.Contains(folder.Text, "\n") || tooWide(home, folder.Text) {
		return false
	}
	if info, err := os.Stat(folder.Text); err != nil || !info.IsDir() {
		return false
	}
	return each(command, func(text string) bool { return narrowText(home, text) })
}

// each asks for the command without its quotes. A backslash before a line break
// joins the lines, or not, by where it stands, so both readings have to hold.
// A name that stands right behind an option letter, as in env -S'cd; find .',
// would not be seen as a word, so bash decides. So it does for an option that
// is quoted or holds a quote or a backslash: without them it is another word.
func each(command string, holds func(string) bool) bool {
	if strings.Contains(command, "$'") || strings.Contains(command, `$"`) || oddOption.MatchString(command) {
		return false
	}
	split, joined := quotes.Replace(command), quotes.Replace(strings.ReplaceAll(command, "\\\n", ""))
	return !glued.MatchString(split) && !glued.MatchString(joined) && holds(split) && holds(joined)
}

// flat says that no named tool walks into folders.
func flat(text string) bool {
	return !walker.MatchString(text) && !walkFlag.MatchString(text)
}

// tooWide says whether folder is one of the huge trees or holds one.
func tooWide(home, folder string) bool {
	folder = path.Clean(folder)
	if folder == "/" {
		return true
	}
	for _, tree := range []string{"", "/.claude", "/.cache", "/himmel_tmp", "/.t3", "/.local/share", "/.local/state"} {
		if strings.HasPrefix(home+tree+"/", folder+"/") {
			return true
		}
	}
	return false
}

// narrowText reports false when any piece of the command could name a huge tree, climb out of a folder or go home.
func narrowText(home, text string) bool {
	text = strings.ReplaceAll(homeWords.Replace(text), "~/", home+"/")
	if strings.Contains(text, "HOME") || tilde.MatchString(text) {
		return false
	}
	const ends = " \t\n;&|<>)"
	for _, at := range pathRun.FindAllStringIndex(text, -1) {
		run, before, after := text[at[0]:at[1]], text[:at[0]], text[at[1]:]
		if (run == "cd" || run == "pushd") && !knownMove.MatchString(after) {
			return false
		}
		for part := range strings.SplitSeq(run, "/") {
			if strings.HasSuffix(part, "..") {
				return false
			}
		}
		slash := strings.IndexByte(run, '/')
		if slash < 0 {
			continue
		}
		startsWord := before == "" || strings.ContainsRune(ends+"(=:,", rune(before[len(before)-1]))
		if slash > 0 && run[0] != '-' && startsWord {
			continue
		}
		root := run[slash:]
		if tooWide(home, root) {
			return false
		}
		whole := after == "" || strings.ContainsRune(ends, rune(after[0]))
		if !whole && tooWide(home, root[:strings.LastIndexByte(root, '/')+1]) {
			return false
		}
	}
	return true
}
