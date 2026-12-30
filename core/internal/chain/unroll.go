package chain

import (
	"bytes"
	"encoding/json"
	"reflect"
	"regexp"
	"strings"

	"mvdan.cc/sh/v3/syntax"
	"mvdan.cc/sh/v3/syntax/typedjson"
)

const (
	unrollMaxItems = 16
	unrollMaxBytes = 8 * 1024
)

var (
	unrollItem = regexp.MustCompile(`^[A-Za-z0-9._/@%+:,-][A-Za-z0-9._/@%+=:,-]*$`)
	unrollName = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
	hookArray  = regexp.MustCompile(`_functions$`)
	braceTilde = regexp.MustCompile(`[{}]|~[^/]*$`)

	unrollSpecial = set("aliases", "argv", "auto_resume", "builtins", "cdpath", "commands", "dirstack", "dis_aliases", "dis_builtins",
		"dis_functions", "dis_functions_source", "dis_galiases", "dis_patchars", "dis_reswords",
		"dis_saliases", "epochtime", "errnos", "fignore", "fpath", "funcfiletrace", "funcsourcetrace",
		"funcstack", "functions", "functions_source", "functrace", "galiases", "histchars", "history",
		"historywords", "jobdirs", "jobstates", "jobtexts", "keymaps", "langinfo", "mailpath", "manpath",
		"mapfile", "module_path", "modules", "nameddirs", "options", "parameters", "patchars", "path",
		"pipestatus", "prompt", "psvar", "reswords", "saliases", "signals", "status", "sysparams",
		"termcap", "terminfo", "userdirs", "usergroups", "watch", "widgets", "zcurses_attrs",
		"zcurses_colors", "zcurses_keycodes", "zcurses_windows", "zsh_eval_context",
		"zsh_scheduled_events")
	unrollBodyTypes = set("CallExpr", "BinaryCmd", "Block", "Subshell", "IfClause", "CmdSubst", "ProcSubst",
		"Word", "Lit", "SglQuoted", "DblQuoted", "ParamExp")
	unrollCommands = set("cat", "cmp", "cut", "diff", "du", "echo", "file", "git", "grep", "head", "jq", "ls", "readlink",
		"realpath", "rg", "sort", "stat", "tail", "uniq", "wc")
	paramExpOperators = []string{"Excl", "Length", "Width", "Index", "Slice", "Repl", "Names", "Exp"}
)

func set(items ...string) map[string]bool {
	m := make(map[string]bool, len(items))
	for _, s := range items {
		m[s] = true
	}
	return m
}

type node = map[string]any

func asNode(v any) node {
	n, _ := v.(map[string]any)
	return n
}

func asList(v any) []any {
	l, _ := v.([]any)
	return l
}

func str(v any) string {
	s, _ := v.(string)
	return s
}

func truthy(v any) bool {
	switch t := v.(type) {
	case nil:
		return false
	case bool:
		return t
	case string:
		return t != ""
	case float64:
		return t != 0
	}
	return true
}

func offset(n node, key string) int {
	f, _ := asNode(n[key])["Offset"].(float64)
	return int(f)
}

func parseShell(text string) node {
	f, err := syntax.NewParser(syntax.KeepComments(true), syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(text), "")
	if err != nil {
		return nil
	}
	var buf bytes.Buffer
	if typedjson.Encode(&buf, f) != nil {
		return nil
	}
	var tree any
	if json.Unmarshal(buf.Bytes(), &tree) != nil {
		return nil
	}
	return asNode(tree)
}

func printStmts(stmts []any) (string, bool) {
	raw, err := json.Marshal(node{"Type": "File", "Stmts": stmts})
	if err != nil {
		return "", false
	}
	f, err := typedjson.Decode(bytes.NewReader(raw))
	if err != nil {
		return "", false
	}
	var out bytes.Buffer
	if syntax.NewPrinter().Print(&out, f) != nil {
		return "", false
	}
	return out.String(), true
}

func wordByte(b byte) bool {
	return b == '_' || (b >= '0' && b <= '9') || (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z')
}

func countWord(text, word string) int {
	n := 0
	for i := 0; ; {
		j := strings.Index(text[i:], word)
		if j < 0 {
			return n
		}
		start, end := i+j, i+j+len(word)
		if (start == 0 || !wordByte(text[start-1])) && (end == len(text) || !wordByte(text[end])) {
			n++
			i = end
		} else {
			i = start + 1
		}
	}
}

func isNameRef(n node, name string, named bool) bool {
	return named && n["Type"] == "ParamExp" && asNode(n["Param"]) != nil && asNode(n["Param"])["Value"] == name
}

func isCommandName(word any) bool {
	parts := asList(asNode(word)["Parts"])
	if len(parts) != 1 {
		return false
	}
	p := asNode(parts[0])
	return p["Type"] == "Lit" && unrollCommands[str(p["Value"])]
}

func bodyRefs(body any, name string, named bool, src []byte) ([]node, bool) {
	var refs []node
	ok := true
	var visit func(v any, quoted bool, siblings []any)
	visit = func(v any, quoted bool, siblings []any) {
		if !ok {
			return
		}
		if list, isList := v.([]any); isList {
			for _, child := range list {
				visit(child, quoted, siblings)
			}
			return
		}
		n := asNode(v)
		if n == nil {
			return
		}
		typ := str(n["Type"])
		if truthy(n["Hdoc"]) || (typ != "" && !unrollBodyTypes[typ]) {
			ok = false
			return
		}
		if typ == "CallExpr" {
			args := asList(n["Args"])
			if len(asList(n["Assigns"])) > 0 || len(args) == 0 || !isCommandName(args[0]) {
				ok = false
				return
			}
		}
		if typ == "ParamExp" {
			for _, op := range paramExpOperators {
				if truthy(n[op]) {
					ok = false
					return
				}
			}
			if end := offset(n, "End"); truthy(n["Short"]) && end < len(src) && strings.IndexByte("[:({", src[end]) >= 0 {
				ok = false
				return
			}
		}
		if isNameRef(n, name, named) {
			if !quoted {
				for _, s := range siblings {
					if p := asNode(s); p["Type"] == "Lit" && braceTilde.MatchString(str(p["Value"])) {
						ok = false
						return
					}
				}
			}
			refs = append(refs, n)
			return
		}
		for key, value := range n {
			switch value.(type) {
			case map[string]any, []any:
			default:
				continue
			}
			switch {
			case typ == "CmdSubst":
				visit(value, false, siblings)
			case key == "Parts":
				visit(value, quoted || typ == "DblQuoted", asList(value))
			default:
				visit(value, quoted, siblings)
			}
		}
	}
	visit(body, false, nil)
	return refs, ok
}

type loop struct {
	name  string
	words []string
	body  []any
}

func unrollableLoop(stmt node, src []byte, env map[string]bool) *loop {
	l := asNode(stmt["Cmd"])
	if l == nil || l["Type"] != "ForClause" || truthy(l["Select"]) {
		return nil
	}
	if truthy(stmt["Negated"]) || truthy(stmt["Background"]) || len(asList(stmt["Redirs"])) > 0 {
		return nil
	}
	iter := asNode(l["Loop"])
	if iter == nil || iter["Type"] != "WordIter" {
		return nil
	}
	name := str(asNode(iter["Name"])["Value"])
	if !unrollName.MatchString(name) || unrollSpecial[name] || hookArray.MatchString(name) || env[name] {
		return nil
	}
	items := asList(iter["Items"])
	if len(items) == 0 || len(items) > unrollMaxItems {
		return nil
	}
	words := make([]string, 0, len(items))
	for _, item := range items {
		parts := asList(asNode(item)["Parts"])
		if len(parts) != 1 || asNode(parts[0])["Type"] != "Lit" || !unrollItem.MatchString(str(asNode(parts[0])["Value"])) {
			return nil
		}
		words = append(words, str(asNode(parts[0])["Value"]))
	}
	body := asList(l["Do"])
	from, to := offset(l, "DoPos")+2, offset(l, "DonePos")
	if from > to || to > len(src) {
		return nil
	}
	refs, ok := bodyRefs(body, name, true, src)
	if !ok || countWord(string(src[from:to]), name) != len(refs) {
		return nil
	}
	start, end := offset(stmt, "Pos"), offset(stmt, "End")
	if start > end || end > len(src) {
		return nil
	}
	if countWord(string(src[:start])+string(src[end:]), name) != 0 {
		return nil
	}
	return &loop{name: name, words: words, body: body}
}

func isPosition(v any) bool {
	n := asNode(v)
	if n == nil {
		return false
	}
	_, off := n["Offset"]
	_, line := n["Line"]
	return off && line
}

func substituteWord(v any, name, word string) any {
	if list, ok := v.([]any); ok {
		out := make([]any, len(list))
		for i, child := range list {
			out[i] = substituteWord(child, name, word)
		}
		return out
	}
	n := asNode(v)
	if n == nil {
		return v
	}
	if isNameRef(n, name, true) {
		return node{"Type": "Lit", "Value": word}
	}
	out := node{}
	for k, val := range n {
		if k != "Comments" && !isPosition(val) {
			out[k] = substituteWord(val, name, word)
		}
	}
	return out
}

func normalizeTree(v any) any {
	if list, ok := v.([]any); ok {
		var out []any
		for _, child := range list {
			c := normalizeTree(child)
			if len(out) > 0 {
				last := asNode(out[len(out)-1])
				if cn := asNode(c); last != nil && cn != nil && last["Type"] == "Lit" && cn["Type"] == "Lit" {
					out[len(out)-1] = node{"Type": "Lit", "Value": str(last["Value"]) + str(cn["Value"])}
					continue
				}
			}
			out = append(out, c)
		}
		return out
	}
	n := asNode(v)
	if n == nil {
		return v
	}
	out := node{}
	for k, val := range n {
		if k != "Comments" && !isPosition(val) {
			out[k] = normalizeTree(val)
		}
	}
	return out
}

// Unroll returns command with each qualifying literal `for` loop replaced by
// its iterations, or ok=false to keep the original text. env names the
// variables of the core's own environment, which a loop must not shadow.
func Unroll(command string, env map[string]bool) (string, bool) {
	if len(command) > unrollMaxBytes || countWord(command, "for") == 0 || countWord(command, "done") == 0 {
		return "", false
	}
	tree := parseShell(command)
	stmts := asList(tree["Stmts"])
	if tree == nil || stmts == nil {
		return "", false
	}
	src := []byte(command)
	var pieces []string
	var expected []any
	cursor := 0
	prefixChecked := true
	for _, s := range stmts {
		stmt := asNode(s)
		var l *loop
		if prefixChecked && stmt != nil {
			l = unrollableLoop(stmt, src, env)
		}
		if l == nil {
			if _, ok := bodyRefs([]any{s}, "", false, src); prefixChecked && !ok {
				prefixChecked = false
			}
			expected = append(expected, s)
			continue
		}
		var unrolled []any
		for _, w := range l.words {
			unrolled = append(unrolled, asList(substituteWord(l.body, l.name, w))...)
		}
		printed, ok := printStmts(unrolled)
		if !ok {
			return "", false
		}
		pieces = append(pieces, string(src[cursor:offset(stmt, "Pos")]), printed)
		cursor = offset(stmt, "End")
		expected = append(expected, unrolled...)
	}
	if len(pieces) == 0 {
		return "", false
	}
	pieces = append(pieces, string(src[cursor:]))
	out := strings.Join(pieces, "")
	if len(out) > unrollMaxBytes {
		return "", false
	}
	check := parseShell(out)
	if check == nil || !reflect.DeepEqual(normalizeTree(asList(check["Stmts"])), normalizeTree(expected)) {
		return "", false
	}
	return out, true
}
