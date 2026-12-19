package shell

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"testing"

	"mvdan.cc/sh/v3/expand"
	"mvdan.cc/sh/v3/syntax"
)

const scripts = "../../../scripts/"

// Read the suites' command arguments, never executing the suites or their
// payloads. Only the fixture roots and newline are needed to expand them.
func corpus(t *testing.T) []string {
	t.Helper()
	var rows []string
	cfg := &expand.Config{Env: expand.ListEnviron("nl=\n", "_PR=/fixture/main", "_WR=/fixture/work"), NoUnset: true}
	for _, suite := range []string{"lib/test-bash-ast.sh", "hooks/test-block-write-into-main-checkout-ast.sh"} {
		src, err := os.ReadFile(scripts + suite)
		if err != nil {
			t.Fatal(err)
		}
		f, err := Parse(bytes.NewReader(src))
		if err != nil {
			t.Fatal(err)
		}
		start := len(rows)
		for n := range syntax.Preorder(f) {
			call, ok := n.(*syntax.CallExpr)
			if !ok || len(call.Args) == 0 {
				continue
			}
			var arg int
			switch call.Args[0].Lit() {
			case "row":
				arg = 2
			case "rc_row":
				arg = 4
			case "_ast_row":
				arg = 3
			default:
				continue
			}
			text, err := expand.Literal(cfg, call.Args[arg])
			if err != nil {
				t.Fatalf("%s:%d: %v", suite, call.Pos().Line(), err)
			}
			rows = append(rows, text)
		}
		if len(rows) == start {
			t.Fatalf("no rows in %s", suite)
		}
		t.Logf("%s: %d rows", suite, len(rows)-start)
	}
	fixture, err := os.ReadFile(scripts + "lib/fixtures/bash-ast/heredoc-brace-groups.cmd")
	if err != nil {
		t.Fatal(err)
	}
	return append(rows, string(fixture), "echo "+strings.Repeat("{a,b}", 18),
		"", "# comment", "if then", "for ((i = 0; i < 2; i++)); do cat x; done",
		`echo {a,{b,c}} {a,b}{c,d} {A..a..3} {z..a..-2} {01..-5..0} {-02..3} {5..-1..2}`,
		`echo {1..64} {1..65} {1..8}{a..h} {1..9}{a..h} {a..z..1000000} {x} {b,c`,
		`echo \{a,b\} '{a,b}' "x*"* "a/"? \* f[0] d/*.x$y @(foo|bar) x\ y`,
		`echo ~ ~/x ~other/dir A=~/x "A=~" '$HOME' "$HOME" ${HOME} ${HOME:-no} ${#HOME} ${!HOME} ${HOME:1} ${HOME/a/b}`,
		`HOME=/else; echo ~ "$HOME" ~/$x`, `echo $PWD ${PWD}/a "$(pwd)/b" "x$PWD" $PWD$x $(pwd -P)`,
		`echo $PWD # PWD`, `echo $HOME # HOME`, `echo ''$x $"foo" "$x" \~user ${x:-$(sleep 1)}`,
		`echo $'\101\x42\n\t\077' $'\x1f' $'\u0041' $'\777' $'é' $'\c' $'\q' $'\n\a\q'`,
		"echo a\\\nb \"q\\$x\\z\" `pwd`", `x= a=(one "two" $(cmd)) b=([2]=three); echo $((i+1)) <(cat) >(tee) $(echo $(pwd))`,
		`! foo 2>&1 |& bar & >out; exec 3<>file; read x <<<"hi"`,
		"cat <<EOF\n$(echo data) $x\nEOF\ncat <<'EOF'\n$(untouched)\nEOF\n",
		`if a; then b; elif c; then d; else e; fi; until x; do y; done`,
		`select x in a b; do break; done; case "$x" in (a|b) echo a;; (*) :;; esac`,
		"cat <<'EOF'\nkey[0]=value\nEOF\n",
		`echo a[b$foo] "f[0]" 'f[x]' foo\[bar] [f] path[0]/file; a=foo[0]; cat >out[0]`,
		`echo ${arr[0]} ${PWD##*/} "x$(pwd)/" $(pwd)/foo $PWD/foo ${PWD}suffix`,
		`echo {,} a{,b} {1..1} {a..a} {1..-02..-1} {1..2..0} {x{1..2}} {a,b\,c}`,
		`foo=1 bar=2 baz; arr=(); x=; { echo hi; } 3>&-; (a && b || c) |& d`,
		`echo "$(echo $(echo $(pwd)))" <(cat <(echo ok)) ${foo:-$(echo hi)}`,
		`coproc echo hi; time -p -- echo hello; for ((;;)); do break; done`,
		`function f { :; }; time -p f; coproc worker { x; }; time`,
		`declare -a a=(one two); export b="$x"; let i++; (( a[i] = 2 )); [[ "$x" == foo* && -n $(echo y) ]]`,
	)
}

func output(t *testing.T, stdin []byte, name string, args ...string) []byte {
	t.Helper()
	c := exec.Command(name, args...)
	c.Stdin = bytes.NewReader(stdin)
	out, err := c.Output()
	if err != nil {
		if exit, ok := err.(*exec.ExitError); ok {
			t.Fatalf("%s: %v: %s", name, err, exit.Stderr)
		}
		t.Fatalf("%s: %v", name, err)
	}
	return out
}

func TestShellParity(t *testing.T) {
	// The wrapper embeds the library for installation. Parity is only
	// meaningful while the checked-in oracle and installed model agree.
	wrapper, err := os.ReadFile(scripts + "lib/bash-ast.sh")
	if err != nil {
		t.Fatal(err)
	}
	library, err := os.ReadFile(scripts + "hooks/lib/bash-ast.jq")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(wrapper, append(library, []byte("BASH_AST_JQ_EOF")...)) {
		t.Fatal("bash-ast.sh differs from bash-ast.jq")
	}
	// The Core workflow's runner has no shfmt; shell-unit requires it.
	for _, tool := range []string{"shfmt", "jq"} {
		if _, err := exec.LookPath(tool); err != nil {
			if os.Getenv("HIMMEL_REQUIRE_SHFMT") == "1" {
				t.Fatalf("%s is required (HIMMEL_REQUIRE_SHFMT=1): %v", tool, err)
			}
			t.Skipf("skipping shell parity oracle: %s not installed (set HIMMEL_REQUIRE_SHFMT=1 to require)", tool)
		}
	}
	bin := filepath.Join(t.TempDir(), "himmel-core")
	output(t, nil, "go", "build", "-o", bin, "../../cmd/himmel-core")
	t.Setenv("HOME", "/fixture/home[1]")
	var version struct {
		Sh string `json:"mvdan_sh"`
	}
	if err := json.Unmarshal(output(t, nil, bin, "version", "--json"), &version); err != nil {
		t.Fatal(err)
	}
	station := strings.TrimSpace(string(output(t, nil, "shfmt", "--version")))
	t.Logf("shfmt %s, mvdan.cc/sh/v3 %s", station, version.Sh)
	// Copy the HOME taint rule from positions(). The model itself is loaded
	// from the live jq library; its inlined copy is checked by test-bash-ast.
	const oracle = `import "bash-ast" as ba;
 ([walk(if type == "object" and .Type? == "ParamExp" then del(.Param) else . end)
 | .. | strings | select(test("HOME"))] | length > 0 or $home == "") as $ht
 | ba::model({home:$home,home_taint:$ht})`
	rows := corpus(t)
	valid, rejected := 0, 0
	for i, src := range rows {
		t.Run(fmt.Sprintf("%03d", i), func(t *testing.T) {
			t.Logf("%.160q", src)
			c := exec.Command("shfmt", "-ln", "bash", "--to-json")
			c.Stdin = strings.NewReader(src)
			ast, err := c.Output()
			if err != nil {
				if src != "if then" && !strings.Contains(src, "'never closed") {
					t.Fatalf("shfmt: %v", err)
				}
				for _, args := range [][]string{{"debug", "shell"}, {"debug", "shell", "--ast"}} {
					cmd := exec.Command(bin, args...)
					cmd.Stdin = strings.NewReader(src)
					out, err := cmd.Output()
					var ee *exec.ExitError
					if !errors.As(err, &ee) || ee.ExitCode() != 2 || len(out) != 0 {
						t.Fatalf("parse failure: %v %s", err, out)
					}
				}
				rejected++
				return
			}
			got := output(t, []byte(src), bin, "debug", "shell", "--ast")
			if !bytes.Equal(ast, got) {
				t.Errorf("AST byte mismatch: shfmt %s vs mvdan.cc/sh/v3 %s", station, version.Sh)
			}
			want := output(t, ast, "jq", "-L", scripts+"hooks/lib", "--arg", "home", os.Getenv("HOME"), oracle)
			got = output(t, []byte(src), bin, "debug", "shell")
			var a, b any
			if json.Unmarshal(want, &a) != nil || json.Unmarshal(got, &b) != nil || !reflect.DeepEqual(a, b) {
				t.Errorf("model mismatch\nwant %s\n got %s", want, got)
			}
			valid++
		})
	}
	t.Logf("%d AST and model comparisons, %d parse rejections", valid, rejected)
}

func TestRegexParity(t *testing.T) {
	t.Setenv("LC_ALL", "C")
	if _, err := regexp.CompilePOSIX(`(x)\1`); err == nil {
		t.Fatal("backreference accepted")
	}
	lines := []string{"", "~", "~/file", "x=~", "a_1=~/file", "1=~", "~=~", "_=", "A=~name", "~name", "a..Z", "01..-5..0", "-2..4..-1", "1..2..", "one..two", "a..3", "a...z", "1..1000000"}
	for _, src := range corpus(t) {
		lines = append(lines, strings.Split(src, "\n")...)
	}
	for _, re := range []*regexp.Regexp{sequence, tildePrefix} {
		// Compare matched text as well as acceptance (leftmost-longest).
		var matches strings.Builder
		for i, s := range lines {
			if m := re.FindString(s); m != "" {
				fmt.Fprintf(&matches, "%d:%s\n", i+1, m)
			}
		}
		want := output(t, []byte(strings.Join(lines, "\n")+"\n"), "grep", "-E", "-n", "-o", "-e", re.String())
		if matches.String() != string(want) {
			t.Errorf("%s: Go %q, grep %q", re, matches.String(), want)
		}
	}
	t.Logf("2 patterns x %d lines", len(lines))
}

func TestModel(t *testing.T) {
	f, err := Parse(strings.NewReader("echo ~/$x $HOME {1..64} {1..65} && cat file"))
	if err != nil {
		t.Fatal(err)
	}
	stmts, err := Model(f, Env{Home: "/fixture", HomeTaint: true})
	if err != nil {
		t.Fatal(err)
	}
	args := stmts[0].Cmd.X.Cmd.Argv
	if args[1].Ambiguity != "ast-unresolved" || args[2].Ambiguity != "home-reassigned" || len(args[3].Values) != 64 || args[4].Type != "amb" {
		t.Errorf("unexpected taint or brace result: %+v", args)
	}
	f.Stmts[0].Cmd.(*syntax.BinaryCmd).Op = 0
	if _, err := Model(f, Env{}); err == nil {
		t.Fatal("unknown operator accepted")
	}
	f.Stmts[0].Cmd = &syntax.TestDecl{}
	if _, err := Model(f, Env{}); err == nil {
		t.Fatal("unknown node accepted")
	}
}
