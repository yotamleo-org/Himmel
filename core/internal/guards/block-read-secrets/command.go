package readsecrets

import (
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

// maxCommand keeps the script's quoted re-rendering below the tokenizer's limit.
const maxCommand = 1500

// programs are the command words for which the script has no rule of its own
// beyond the secret names.
var programs = []string{
	"[", "awk", "basename", "cat", "cd", "cut", "date", "df", "diff", "dirname", "done", "du", "echo", "egrep",
	"false", "fgrep", "fi", "file", "find", "for", "git", "grep", "head", "jq", "ls", "mkdir", "nl", "printf", "pwd",
	"realpath", "rg", "sed", "sort", "stat", "tail", "test", "touch", "tr", "true", "uniq", "wc", "which", "}",
}

var keywords = []string{"!", "{", "do", "elif", "else", "if", "then", "until", "while"}

var (
	unquote = strings.NewReplacer("'", "", `"`, "")
	// unescape also drops the backslashes, as the script does for command words.
	unescape = strings.NewReplacer("'", "", `"`, "", `\`, "")
	finds    = []string{"-exec", "-execdir", "-ok", "-okdir"}
	// variable is the only expansion text takes: $f, $1.
	variable = shell.NewERE(`\$[a-z0-9]`)
)

func lower(c byte) bool { return c >= 'a' && c <= 'z' }

func digit(c byte) bool { return c >= '0' && c <= '9' }

// text holds a command to the characters whose reading the port knows. It
// leaves out heredocs, comments, backticks, ${...}, subshells and `&`.
func text(cmd string) bool {
	var quote byte
	depth := 0
	at := func(i int) byte {
		if i >= 0 && i < len(cmd) {
			return cmd[i]
		}
		return 0
	}
	blank := func(c byte) bool { return strings.IndexByte(" \t\n;\x00", c) >= 0 }
	for i := range len(cmd) {
		c := cmd[i]
		if c > 0x7e || c < 0x20 && (quote != 0 || c != '\n' && c != '\t') {
			return false
		}
		if c == '$' {
			switch n, after := at(i+1), at(i+2); {
			case n == '(' && quote == 0 && after != '(':
			case (lower(n) || digit(n)) && at(i-1) != '\\' &&
				!lower(after|0x20) && !digit(after) && after != '_' && after != ':' && after != '[':
			default:
				return false
			}
		}
		if quote == '\'' {
			if c == quote {
				quote = 0
			}
			continue
		}
		if c == '\\' || c == '`' || c == '#' {
			return false
		}
		if quote == '"' {
			if c == quote {
				quote = 0
			}
			continue
		}
		switch c {
		case '\'', '"':
			quote = c
		case '<':
			return false
		case '{', '}':
			if !blank(at(i-1)) || !blank(at(i+1)) {
				return false
			}
		case '(':
			if at(i-1) != '$' {
				return false
			}
			depth++
		case ')':
			if depth--; depth < 0 {
				return false
			}
		case '&':
			if at(i-1) != '&' && at(i+1) != '&' && at(i-1) != '>' || at(i+1) == '>' {
				return false
			}
		case '|':
			if at(i+1) == '&' {
				return false
			}
		}
	}
	return quote == 0 && depth == 0
}

// command says that the script allows cmd and says nothing. It asks the same of
// every other form of cmd that the script reads: the loop written out, the
// unwrapped forms and the form without its variables.
func (p *proof) command(cmd string, set unwrap.Settings) bool {
	if strings.Contains(cmd, "rtk") {
		return false
	}
	if cmd == "" {
		return true
	}
	key := strconv.Itoa(set.Depth) + strconv.FormatBool(set.NoSkip) + strconv.FormatBool(set.KeepXargs) + cmd
	if p.proven[key] {
		return true
	}
	if len(cmd) > maxCommand || !text(cmd) {
		return false
	}
	plain := unescape.Replace(cmd)
	low := strings.ToLower(plain)
	if names(low) || strings.Contains(strings.ReplaceAll(low, "_", ""), "xtrace") {
		return false
	}
	tokens, ok := shell.Tokenize(cmd)
	if !ok || tokens.Heredoc || tokens.ANSIC || !p.words(tokens, plain) {
		return false
	}
	again := set
	again.NoSkip, again.KeepXargs = false, false
	if strings.Contains(cmd, "for") {
		written, ok := p.unroll(cmd)
		if !ok || !p.command(written, again) {
			return false
		}
	}
	res := unwrap.Run(shell.LocaleFrom(p.in.Env), cmd, set, func(form string, next unwrap.Settings) (bool, string) {
		return !p.command(form, next), ""
	})
	if res.Refused {
		return false
	}
	if strings.ContainsRune(cmd, '$') {
		for _, tool := range []string{"awk", "grep", "sed", "tr"} {
			if _, err := guards.LookPath(p.in, tool); err != nil {
				return false
			}
		}
		bare := variable.ReplaceAll(shell.LocaleFrom(p.in.Env), cmd, func([]string) string { return "" })
		if bare != cmd && !p.command(bare, again) {
			return false
		}
	}
	p.proven[key] = true
	return true
}

// words says that no word of the command can be a secret file's name and no
// part of it begins a program the script has a rule for. The script's readings
// shape what it takes: a quoted glob is read with its quote still in front of
// it; after a cd a bare { beside a reader may match a secret, so it stands
// alone; words after a substitution belong to the command around it, so none
// follow one; and the strings of an awk program that starts commands run
// through the script's rules, so such a program gets no answer.
func (p *proof) words(tokens shell.Tokens, plain string) bool {
	pieces := strings.FieldsFunc(plain, func(r rune) bool { return strings.ContainsRune(" \t\n;|&()>", r) })
	segments := make([][]string, len(tokens.Separators))
	for _, t := range tokens.Words {
		if strings.ContainsAny(t.Text, "*?[") && t.Text != "[" {
			if t.Globs || !t.Quoted || t.Assignment || strings.ContainsAny(t.Text, `'"`) || !p.noQuoteNames() {
				return false
			}
		}
		if strings.Contains(t.Text, "{") && traces(t.Text) {
			return false
		}
		pieces = append(pieces, unquote.Replace(t.Text), unescape.Replace(t.Text))
		if t.Redirect == "" {
			segments[t.Segment] = append(segments[t.Segment], unescape.Replace(t.Text))
		}
	}
	for _, t := range tokens.Words {
		if t.Globs && strings.Contains(t.Text, "{") && (t.Redirect != "" || len(segments[t.Segment]) != 1) {
			return false
		}
	}
	for _, segment := range segments {
		if !known(segment) {
			return false
		}
	}
	for _, t := range tokens.Words {
		if t.Segment > 0 && tokens.Separators[t.Segment-1] == ")" {
			return false
		}
	}
	if strings.Contains(plain, "awk") {
		for _, t := range tokens.Words {
			w := unescape.Replace(t.Text)
			if strings.Contains(w, "system") || strings.Contains(w, "getline") || strings.Contains(w, "|") {
				return false
			}
		}
	}
	visits, ok := p.visits(segments)
	if !ok {
		return false
	}
	searches := slices.ContainsFunc(segments, searching)
	here := slices.ContainsFunc(segments, readsHere)
	for _, piece := range pieces {
		base := strings.TrimSuffix(piece[strings.LastIndexByte(piece, '/')+1:], ".exe")
		if strings.Contains(unwrap.Shells, " "+base+" ") || slices.Contains(finds, piece) {
			return false
		}
		for _, d := range visits {
			if !p.from(d).candidates(piece) || searches && (here && p.from(d).login("") || p.from(d).login(piece)) {
				return false
			}
		}
	}
	return true
}

var plainSearch = regexp.MustCompile(`^-[rnilRcowEFhHq]+$`)

// searching says that the segment may go through a folder: grep does it only
// with an option.
func searching(words []string) bool {
	deep := slices.ContainsFunc(words, func(w string) bool {
		return strings.HasPrefix(w, "--") || strings.HasPrefix(w, "-") && strings.ContainsAny(w, "rRd")
	})
	return slices.ContainsFunc(words, func(w string) bool {
		return w == "rg" || w == "xargs" || strings.HasSuffix(w, "rgrep") || deep && strings.HasSuffix(w, "grep")
	})
}

// readsHere says that the segment may search the folder it runs in: it is no
// plain search with a pattern and a path.
func readsHere(words []string) bool {
	if !searching(words) {
		return false
	}
	named := 0
	for _, w := range words {
		if !strings.HasPrefix(w, "-") {
			named++
		} else if !plainSearch.MatchString(w) {
			return true
		}
	}
	return named < 3 || !strings.HasSuffix(words[0], "grep") && words[0] != "rg"
}

// known steps to a segment's command word as the script's g4_scan does.
func known(words []string) bool {
	for i, w := range words {
		switch {
		case strings.HasPrefix(w, "-"), len(w) > 1 && lower(w[0]) && w[1] == '=', slices.Contains(keywords, w):
		case w == "xargs":
			if i+1 < len(words) && strings.HasPrefix(words[i+1], "-") {
				return false
			}
		case w == "set":
			return slices.Equal(words[i:], []string{"set", "-o", "pipefail"})
		default:
			return slices.Contains(programs, w)
		}
	}
	return true
}

// traces says that the letters of "xtrace" stand in s in that order.
func traces(s string) bool {
	left := "xtrace"
	for _, r := range strings.ToLower(s) {
		if left != "" && r == rune(left[0]) {
			left = left[1:]
		}
	}
	return left == ""
}

func (p *proof) noQuoteNames() bool {
	entries, err := os.ReadDir(p.dir)
	return err == nil && !slices.ContainsFunc(entries, func(e os.DirEntry) bool {
		return strings.HasPrefix(e.Name(), "'") || strings.HasPrefix(e.Name(), `"`)
	})
}
