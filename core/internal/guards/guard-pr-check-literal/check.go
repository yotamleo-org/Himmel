// Package prcheck answers as scripts/hooks/guard-pr-check-literal.sh, only where
// that script cannot refuse; every other call gets no answer.
package prcheck

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

var targets = []string{
	"clear-review-marker.sh", "cr-scores.sh", "doc-freshness-advisory.sh", "docs-audit-panel.sh",
	"impacted-suites.sh", "known-findings.sh", "ledger-append.sh", "orphan-check.sh", "panel-first-pass.sh",
	"pr-check-context.sh", "pr-check-env.sh", "review-round.sh", "write-verdicts.sh",
	"merge-on-green.sh", "merge-fork-pr.sh", "go.sh", "himmel-gate.sh", "write-verdict.sh",
	"chief-wait.sh", "console-wait.sh",
}

var (
	named    = []string{"pr-check", "cr/", "handover/", "-kit/"}
	executed = []string{"GIT_", "EDITOR", "VISUAL", "PAGER", "--config-env", "HIMMEL_REPO"}
	unquote  = strings.NewReplacer("'", "", `"`, "", `\`, "")
	// pathVariable is the start of a command the script rewrites before it reads it.
	pathVariable = regexp.MustCompile(`\A[^A-Za-z]*[A-Za-z][A-Za-z0-9]?=/`)
	expansion    = regexp.MustCompile(`\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|\$[-@*#?$!0-9]`)
)

// Check allows a call, or gives no answer.
func Check(in guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("guard-pr-check-literal: ", &d, &err)
	cmd, bash, ok := command(in)
	why := "input"
	if ok {
		why = ""
		if bash {
			why = doubt(cmd)
		}
	}
	if why != "" {
		return guards.Decision{}, fmt.Errorf("%w: %s", guards.ErrNoAnswer, why)
	}
	return guards.Decision{}, nil
}

func command(in guards.Input) (cmd string, bash, ok bool) {
	payload := string(in.Payload)
	if !utf8.ValidString(payload) || strings.ContainsRune(payload, 0) {
		return "", false, false
	}
	if _, err := guards.LookPath(in, "jq"); err != nil {
		return "", false, false
	}
	docs, err := hookjson.Stream(payload)
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return "", false, false
	}
	tool, ok := text(docs[0], "tool_name")
	if !ok || strings.ContainsAny(tool, "\r\n\x00") {
		return "", false, false
	}
	cmd, ok = text(docs[0], "tool_input", "command")
	if !ok {
		return "", false, false
	}
	if tool != "Bash" && tool != "" {
		return "", false, true
	}
	cmd = strings.TrimRight(cmd, "\n")
	return strings.ReplaceAll(cmd, "\r", ""), true, cmd != "" && !strings.ContainsRune(cmd, 0)
}

func text(doc hookjson.Value, path ...string) (string, bool) {
	v, ok := doc.Path(path...)
	switch {
	case !ok:
		return "", false
	case !v.Truthy():
		return "", true
	}
	return v.Text, v.Kind == hookjson.String
}

// doubt names what keeps the call from being allowed; empty allows it.
func doubt(cmd string) string {
	if pathVariable.MatchString(cmd) {
		return "path-variable"
	}
	if strings.Contains(cmd, "$'") {
		return "ansi-c"
	}
	if strings.Contains(cmd, "env") && strings.Contains(cmd, "${") {
		return "env-braces"
	}
	tokens, ok := shell.Tokenize(cmd)
	if !ok {
		return "untokenized"
	}
	flat := unquote.Replace(strings.ReplaceAll(cmd, "\\\n", ""))
	lower := strings.ToLower(flat)
	switch {
	case containsAny(flat, executed):
		return "git-variable"
	case containsAny(lower, named) || containsAny(strings.ToLower(unquote.Replace(cmd)), named):
		return "guarded-name"
	case gateFolder(lower):
		return "guarded-folder"
	case strings.Contains(flat, "$") && slices.ContainsFunc(targets, func(t string) bool { return strings.Contains(flat, "/"+t) }):
		return "variable-path"
	case slices.ContainsFunc(strings.FieldsFunc(flat, wordBreak), builtGit):
		return "built-git"
	}
	words := tokens.Words
	for start, end := 0, 0; start < len(words); start = end {
		for end = start; end < len(words) && words[end].Segment == words[start].Segment; end++ {
		}
		if executes(tokens, start, end) {
			return "executed-value"
		}
	}
	for i, w := range words {
		if w.Redirect == "" && base(w.Text) == "git" && gitRuns(words, i) {
			return "git-runs"
		}
	}
	if strings.ContainsAny(flat, "[]*?{") && namesTarget(flat) {
		return "guarded-pattern"
	}
	return ""
}

func containsAny(s string, parts []string) bool {
	return slices.ContainsFunc(parts, func(p string) bool { return strings.Contains(s, p) })
}

func wordBreak(r rune) bool { return strings.ContainsRune(" \t\n;|&()<>`", r) }

func builtGit(word string) bool {
	if !strings.Contains(word, "$") {
		return false
	}
	name := base(expansion.ReplaceAllString(word, ""))
	return name == "git" || strings.HasPrefix(name, "git-")
}

// gateFolder says that a folder called cr or handover is spelled.
func gateFolder(lower string) bool {
	words := strings.FieldsFunc(lower, func(r rune) bool {
		return r != '_' && r != '.' && r != '-' && (r < 'a' || r > 'z') && (r < '0' || r > '9')
	})
	return slices.Contains(words, "cr") || slices.Contains(words, "handover")
}

func base(p string) string { return p[strings.LastIndexByte(p, '/')+1:] }

func meta(s string) bool {
	return strings.ContainsAny(strings.ReplaceAll(s, "\\\n", ""), "$`*?[{\\")
}

// executes says that the script might refuse a value of this segment as one
// that git or its shell runs.
func executes(tokens shell.Tokens, start, end int) bool {
	words := tokens.Words
	command, git := -1, -1
	sub := ""
	for i := start; i < end; i++ {
		w := words[i]
		if w.Redirect != "" {
			continue
		}
		if command < 0 && !strings.Contains(w.Text, "=") {
			command = i
		}
		if git < 0 && command >= 0 {
			switch name := base(w.Text); {
			case name == "git":
				git = i
			case strings.HasPrefix(name, "git-") && len(name) > 4:
				git, sub = i, name[4:]
			}
		}
	}
	if command >= 0 {
		if w := words[command]; (w.Expands || w.Globs) && w.Text != "{" && w.Text != "[" && w.Text != "[[" {
			for i := start; i < end; i++ {
				if i != command && words[i].Redirect == "" && meta(words[i].Text) {
					return true
				}
			}
		}
	}
	if git < 0 {
		return false
	}
	substituted := false
	if at := words[start].Segment; at < len(tokens.Separators) {
		switch tokens.Separators[at] {
		case "$(", "`", "<(", ">(":
			substituted = true
		}
	}
	after := func(i int) string {
		if i+1 < len(words) {
			return words[i+1].Text
		}
		return ""
	}
	i := git
	if sub == "" {
		for i = git + 1; i < end && sub == ""; {
			switch w := words[i].Text; {
			case w == "-c":
				if _, value, found := strings.Cut(after(i), "="); found && meta(value) {
					return true
				}
				if substituted && i+1 >= end-1 {
					return true
				}
				i += 2
			case w == "--config-env" || strings.HasPrefix(w, "--config-env="):
				return true
			case w == "-C" || w == "--git-dir" || w == "--work-tree" || w == "--namespace" || w == "--exec-path" || w == "--super-prefix":
				i += 2
			case strings.HasPrefix(w, "-"):
				i++
			default:
				sub = w
				if w == "" {
					return false
				}
			}
		}
	}
	if sub == "" {
		return false
	}
	i++
	if sub == "config" {
		return configRuns(words, i, end, substituted)
	}
	return optionRuns(words, i, end, sub, substituted, after)
}

func plainKey(key string) bool {
	return key == "user.name" || key == "user.email" || key == "user.signingkey" || key == "init.defaultBranch"
}

func configRuns(words []shell.Token, i, end int, substituted bool) bool {
	key, values := "", 0
	for ; i < end; i++ {
		w := words[i].Text
		if strings.HasPrefix(w, "-") {
			continue
		}
		values++
		if values == 1 {
			key = unquote.Replace(w)
		} else if !plainKey(key) && meta(w) {
			return true
		}
	}
	return substituted && !plainKey(key)
}

var reading = []string{
	"log", "diff", "show", "status", "grep", "blame", "ls-files", "rev-parse", "rev-list", "describe", "shortlog",
	"cat-file", "ls-tree", "for-each-ref", "branch", "merge-base", "diff-tree", "name-rev", "whatchanged",
}

var textOptions = []string{
	"--message", "--grep", "--grep-reflog", "--author", "--committer", "--since", "--until", "--after", "--before",
	"--format", "--pretty", "--date", "--sort", "--glob", "--exclude", "--branches", "--tags", "--remotes",
}

func optionRuns(words []shell.Token, i, end int, sub string, substituted bool, after func(int) string) bool {
	exempt := sub == "commit" || sub == "tag" || sub == "notes"
	read := slices.Contains(reading, sub)
	for ; i < end && words[i].Text != "--"; i++ {
		w := words[i].Text
		long := len(w) > 2 && strings.HasPrefix(w, "--")
		short := len(w) > 1 && w[0] == '-' && w[1] != '-' && w[1] != 'O'
		option, value, joined := "", "", false
		switch {
		case w == "--config-env" || strings.HasPrefix(w, "--config-env="):
			return true
		case long && strings.Contains(w[3:], "="):
			option, value, _ = strings.Cut(w, "=")
			joined = true
		case w == "-O":
			option, value = "-O", after(i)
		case strings.HasPrefix(w, "-O"):
			option, value, joined = "-O", w[2:], true
		case long:
			if !read {
				option, value = w, after(i)
			}
		case len(w) > 1 && w[0] == '-' && (w[len(w)-1] == 'm' || w[len(w)-1] == 'F'):
			if !read && !exempt {
				if meta(w[2:]) {
					return true
				}
				option, value = "-short", after(i)
			}
		case short && len(w) > 2:
			if !read {
				option, value = "-short", w[2:]
			}
		case short:
			if !read {
				option, value = "-short", after(i)
			}
		}
		if !joined && strings.HasPrefix(value, "-") {
			value = ""
		}
		switch {
		case option == "" || slices.Contains(textOptions, option):
		case option == "--file":
			if !exempt && meta(value) {
				return true
			}
		case meta(value) || substituted && i+1 >= end-1:
			return true
		}
	}
	return false
}
