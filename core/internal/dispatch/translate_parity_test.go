package dispatch

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"reflect"
	"testing"
)

func TestToolMapCopyEqualsTheRunnersFile(t *testing.T) {
	want, err := os.ReadFile("../../../scripts/hooks/lib/harness-tool-map.json")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(want, toolMapRaw) {
		t.Error("harness-tool-map.json differs from scripts/hooks/lib/harness-tool-map.json; copy it again")
	}
}

func TestTranslateParityWithNode(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	payloads := []string{
		`{"hook_event_name":"preToolUse","tool_name":"Shell","tool_input":{"command":"cat .env","cwd":""}}`,
		`{"hook_event_name":"PreToolUse","tool_name":"run_terminal_command","tool_input":{"command":"ls","timeout":1.5}}`,
		`{"tool_name":"read_file","tool_input":{"target_file":"/x/.env","limit":3}}`,
		`{"tool_name":"read_file","tool_input":{"target_file":"/x","file_path":"/x"}}`,
		`{"tool_name":"read_file","tool_input":{"target_file":"/x","file_path":"/y"}}`,
		`{"hook_event_name":"PostToolUse","tool_name":"read_file","tool_input":{"target_file":"/x","file_path":"/y"}}`,
		`{"tool_name":"grep","tool_input":{"pattern":"a","-i":true}}`,
		`{"tool_name":"search_replace","tool_input":{"file_path":"/x","old_string":"a","new_string":"b"}}`,
		`{"tool_name":"write","tool_input":{"file_path":"/x","content":"<a & b>"}}`,
		`{"tool_name":"write","tool_input":{"file_path":"/x","contents":"a"}}`,
		`{"tool_name":"Shell","tool_input":{"command":"ls","cwd":"/x"}}`,
		`{"tool_name":"grep","tool_input":["a"]}`,
		`{"tool_name":"grep"}`,
		`{"tool_name":"grep","tool_input":{"pattern":"a"},"n":[9007199254740993]}`,
		`{"tool_name":"grep","tool_input":{"pattern":"a"},"n":[-9007199254740991]}`,
		`{"tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":true}`,
		`{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":true}`,
		`{"hook_event_name":"PostToolUse","tool_name":"write","tool_input":{"file_path":"/x","extra":1}}`,
		`{"hook_event_name":"PostToolUseFailure","tool_name":"write","tool_input":"text"}`,
		`{"hook_event_name":"preToolUse","tool_name":"t3-code__task_status","tool_input":{"a":1}}`,
		`{"tool_name":"t3-code__task_status","tool_input":{"tool_name":"t3-code__task_status","tool_input":{"a":1}}}`,
		`{"tool_name":"t3-code__task_status","tool_input":{"tool_name":"t3-code__other","tool_input":{"a":1}}}`,
		`{"tool_name":"other__x","tool_input":{}}`,
		`{"tool_name":"t3-code__","tool_input":{}}`,
		`{"tool_name":"__x","tool_input":{}}`,
		`{"tool_name":"mcp__t3-code__x","tool_input":{}}`,
		`{"hook_event_name":"preToolUse","tool_name":"Bash","tool_input":{"command":"ls","anything":1}}`,
		`{"tool_name":1}`,
		`{"prompt":"hi"}`,
		`[]`,
		`{`,
	}
	const driver = `const {translateToolCall}=require("../../../scripts/hooks/lib/harness-tool-translate.js");
    const cases=JSON.parse(require("fs").readFileSync(0,"utf8"));
    process.stdout.write(JSON.stringify(cases.map(translateToolCall)))`
	cmd := exec.Command("node", "-e", driver)
	cmd.Env = []string{"PATH=" + os.Getenv("PATH")}
	data, err := json.Marshal(payloads)
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stdin = bytes.NewReader(data)
	raw, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatal(err, string(raw))
	}
	var want []struct{ Text, Refuse string }
	if err := json.Unmarshal(raw, &want); err != nil || len(want) != len(payloads) {
		t.Fatal(err, string(raw))
	}
	for i, payload := range payloads {
		got, err := (&Harness{}).translate([]byte(payload))
		if want[i].Refuse != "" {
			if err == nil || err.Error() != want[i].Refuse {
				t.Errorf("%s: Go %v, Node refuses %q", payload, err, want[i].Refuse)
			}
			continue
		}
		if err != nil {
			t.Errorf("%s: Go %v, Node %s", payload, err, want[i].Text)
			continue
		}
		var a, b any
		if json.Unmarshal(got, &a) != nil || json.Unmarshal([]byte(want[i].Text), &b) != nil {
			if string(got) != want[i].Text {
				t.Errorf("%s: Go %s, Node %s", payload, got, want[i].Text)
			}
		} else if !reflect.DeepEqual(a, b) {
			t.Errorf("%s: Go %s, Node %s", payload, got, want[i].Text)
		}
	}
}
