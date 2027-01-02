package wholedisk

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	world := testWorld(t)
	for _, command := range []string{"git status", "printf hello", "printf finder directory", ""} {
		t.Run(command, func(t *testing.T) {
			c := scripttest.Case{Tool: "Bash", Input: command}
			want := world.Shell(t, c, time.Minute)
			if want != (scripttest.Answer{}) {
				t.Fatalf("script gave a decision: %+v", want)
			}
			if got := world.Go(c); got != want {
				t.Fatalf("script %+v, Go %+v", want, got)
			}
		})
	}
}

func TestNarrowSearchIsAnswered(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	world := testWorld(t)
	for _, command := range []string{
		"ls docs",
		"ls -la ~",
		"grep needle ~/notes.txt",
		"grep --color=never needle ~/notes.txt",
		"cat /etc/hosts | grep -i x",
		"find . -type f",
		"rg needle src/app",
		"find /usr/share/doc -name x",
		"rg needle ~/Documents/github/himmel",
		`rg needle "$HOME/Documents/notes"`,
		"cd docs && find . -name x",
		`cd "$place" && find . -name x`,
		"du -sh ~/himmel_tmp/ticket-1",
		"git log HEAD~1 | rg x",
		"rg needle \\\n  src/app",
		"grep -e one '[+-]' notes",
	} {
		t.Run(command, func(t *testing.T) {
			c := call(t, command, "/work")
			want := world.Shell(t, c, time.Minute)
			if want != (scripttest.Answer{}) {
				t.Fatalf("script gave a decision: %+v", want)
			}
			if got := world.Go(c); got != want {
				t.Fatalf("script %+v, Go %+v", want, got)
			}
		})
	}
}

func TestPossibleWideSearchGoesToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{
		"find / -name core",
		"find " + scripttest.RootMark + " -name x",
		"find ~ -type f",
		"fd notes ~",
		"fd -C/ notes",
		"fd --base-directory=/ notes",
		`rg --files "$HOME/.local/share"`,
		"rg x ${HOME}",
		"rg x ~/.claude/",
		"grep -rn needle ~/himmel_tmp",
		"grep --rec needle ~",
		"grep --dereference-rec needle ~",
		"grep -d recurse needle ~",
		`grep -"n"r needle ~`,
		"ls -laR ~",
		"ls --recursi ~",
		"du -sh ~/*",
		"du -sh /ho*",
		"du -sh /{home,usr}",
		"find .. -name x",
		"fd -C.. notes",
		`fd -C".." notes`,
		"fd --base-directory=.. notes",
		`find "/"`,
		`f""ind / -name x; ls`,
		"find $'\\057' -name x",
		"cd && ls -R; cat docs/a",
		"cd; find . -name x; cat docs/a",
		"cd 2>/dev/null; find . -name x",
		"cd >/dev/null; find . -name x",
		"cd ''; find . -name docs/x",
		"cd '' docs; find . -name x",
		"cd $(true); find . -name x",
		"cd -; find . -name x",
		"cd / && find . -name x",
		"find /\\\n -name x",
		"# a\\\ncd ; find . -name docs/x",
		"bash -c 'find ~ -type f'",
		"env -S'bfs /'",
		"env -S'cd; find . -name x'",
		`env -S"cd; find . -name x"`,
		`env -S\bfs\ /`,
		`env -S'c'"d; find . -name x"`,
		"env '-Scd; find . -name x'",
		"env '-Sbfs /'; ls",
		"env -_S'bfs /'",
		"env -_S'cd; find . -name docs/x'",
		"ls '- R' /",
		"ls '-l\nR' /",
		"ls -' R' /",
		`ls \- R /`,
		"grep '- d' recurse needle /",
		"bash <<EOF\nfind ~ -type f\nEOF",
	} {
		t.Run(command, func(t *testing.T) {
			wantBash(t, world.Go(call(t, command, "/work")))
		})
	}
	for _, folder := range []string{"", "/house", "/house/.claude", "/missing", "/../../.."} {
		t.Run("from "+folder, func(t *testing.T) {
			wantBash(t, world.Go(call(t, "find . -name x", folder)))
		})
	}
	t.Run("inside another check", func(t *testing.T) {
		c := call(t, "find . -name x", "/work")
		c.Env = map[string]string{"GUARD_UNWRAP_DEPTH": "1"}
		wantBash(t, world.Go(c))
	})
}

func wantBash(t *testing.T, got scripttest.Answer) {
	t.Helper()
	if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
		t.Fatalf("wanted the call sent to Bash, got %+v", got)
	}
}

// call is a Bash call from a folder of the made-up world, or from its root.
func call(t *testing.T, command, folder string) scripttest.Case {
	t.Helper()
	payload, err := json.Marshal(map[string]any{
		"tool_name": "Bash", "cwd": scripttest.RootMark + folder,
		"tool_input": map[string]string{"command": command},
	})
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.Case{Input: string(payload)}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-whole-disk-search.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
