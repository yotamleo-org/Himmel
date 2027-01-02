package agyfence

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

// Where Go answers, the script must let the same call through without a word.
// Each call it refuses must have been handed to it.
func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-antigravity-read-fence.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	const root = scripttest.RootMark
	vault := map[string]string{"LUNA_VAULT_PATH": root + "/other", "LUNA_VAULT": root + "/other"}
	type object = map[string]any
	for name, tc := range map[string]struct {
		layout, tool string
		args         object
		extra        object
		env          map[string]string
		dir          string
		handed       bool
	}{
		"read":                        {tool: "Read", args: object{"file_path": root + "/work/a.md"}},
		"read from the folder":        {tool: "Read", args: object{"file_path": "sub/b.txt"}},
		"read a folder":               {tool: "Read", args: object{"file_path": root + "/work/sub"}, handed: true},
		"read a missing file":         {tool: "Read", args: object{"file_path": root + "/work/c.md"}, handed: true},
		"read without a path":         {tool: "Read", args: object{}, handed: true},
		"read through a link":         {tool: "Read", args: object{"file_path": root + "/work/link.md"}, handed: true},
		"read through a linked dir":   {tool: "Read", args: object{"file_path": root + "/work/away/.gemini/config/x.json"}, handed: true},
		"read upwards":                {tool: "Read", args: object{"file_path": "../other/.gemini/config/x.json"}, handed: true},
		"read upwards, free":          {tool: "Read", args: object{"file_path": root + "/work/sub/../a.md"}, handed: true},
		"read the settings":           {tool: "Read", args: object{"file_path": root + "/house/.gemini/settings.json"}, handed: true},
		"read the settings, home":     {tool: "Read", args: object{"file_path": "~/.gemini/settings.json"}, handed: true},
		"read with a number":          {tool: "Read", args: object{"file_path": 3}, handed: true},
		"read, other fields too":      {tool: "Read", args: object{"file_path": root + "/work/a.md"}, extra: object{"toolCall": object{"name": "read_file"}}, handed: true},
		"read without a home":         {tool: "Read", args: object{"file_path": root + "/work/a.md"}, env: map[string]string{"HOME": ""}, handed: true},
		"read, lists":                 {layout: "lists", tool: "Read", args: object{"file_path": root + "/work/a.md"}},
		"read a listed file":          {layout: "lists", tool: "Read", args: object{"file_path": root + "/private/b.md"}},
		"read, list not readable":     {layout: "listunread", tool: "Read", args: object{"file_path": root + "/work/a.md"}, handed: true},
		"read, list folder lost":      {layout: "listlost", tool: "Read", args: object{"file_path": root + "/work/a.md"}, handed: true},
		"read, other list folder":     {layout: "listlost", tool: "Read", args: object{"file_path": root + "/work/a.md"}, env: map[string]string{"CLAUDE_GLM_CONFIG_DIR": root + "/house/none"}},
		"read, lists by broken link":  {tool: "Read", args: object{"file_path": root + "/work/a.md"}, env: map[string]string{"CLAUDE_GLM_CONFIG_DIR": root + "/broken/../none"}, handed: true},
		"read in a linked folder":     {tool: "Read", args: object{"file_path": root + "/work/a.md"}, dir: "linked", handed: true},
		"read, bad marker":            {layout: "marked", tool: "Read", args: object{"file_path": root + "/work/a.md"}, env: vault, handed: true},
		"read, good marker":           {layout: "marked", tool: "Read", args: object{"file_path": root + "/good/a.md"}, env: vault, handed: true},
		"read, salus":                 {layout: "salus", tool: "Read", args: object{"file_path": root + "/work/a.md"}},
		"command":                     {tool: "Bash", args: object{"command": "ls -la && git status"}},
		"command, free upwards":       {tool: "Bash", args: object{"command": "cat ../work/a.md"}},
		"command, settings":           {tool: "Bash", args: object{"command": "cat ~/.gemini/settings.json"}, handed: true},
		"command, settings in pieces": {tool: "Bash", args: object{"command": `cat ~/.gem"in"i/con\fig/x`}, handed: true},
		"command, settings in turns":  {tool: "Bash", args: object{"command": "cat ~/.GEMINI/x/../config/y"}, handed: true},
		"command, token":              {tool: "Bash", args: object{"command": "cat Antigravity-oauth-token"}, handed: true},
		"command, deep path":          {tool: "Bash", args: object{"command": "cat " + strings.Repeat("a/../", 40) + "b"}, handed: true},
		"command in a linked folder":  {tool: "Bash", args: object{"command": "cat x.json"}, extra: object{"cwd": root + "/work/away/.gemini/config"}, handed: true},
		"command, no folder":          {tool: "Bash", args: object{"command": "ls"}, extra: object{"cwd": nil}},
		"command, number":             {tool: "Bash", args: object{"command": "ls"}, extra: object{"artifactDirectoryPath": 7}, handed: true},
		"another tool":                {tool: "read_resource", args: object{"Uri": "file:///x/.gemini/config"}, handed: true},
	} {
		t.Run(name, func(t *testing.T) {
			payload := object{"session_id": "s-1", "tool_name": tc.tool, "cwd": root + "/work", "tool_input": tc.args}
			for k, v := range tc.extra {
				payload[k] = v
			}
			raw, err := json.Marshal(payload)
			if err != nil {
				t.Fatal(err)
			}
			c := scripttest.Case{Layout: tc.layout, Input: string(raw), Env: tc.env, Dir: tc.dir}
			got, want := world.Go(c), world.Shell(t, c, time.Minute)
			if handed := strings.Contains(got.Message, guards.ErrNoAnswer.Error()); handed != tc.handed {
				t.Fatalf("handed to the script %v, wanted %v: Go %+v, script %+v", handed, tc.handed, got, want)
			}
			if !tc.handed && want != (scripttest.Answer{}) {
				t.Fatalf("Go lets through what the script answers with %+v", want)
			}
		})
	}
}
