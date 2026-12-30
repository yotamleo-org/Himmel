package guards

import "testing"

func TestCall(t *testing.T) {
	t.Parallel()
	for payload, want := range map[string]string{
		`{"tool_name":"Bash","tool_input":{"command":"ls"}}`:             "ls",
		`{"tool_name":"Bash","tool_input":{"cmd":"ls"}}`:                 "ls",
		`{"tool_name":"Bash","tool_input":{"command":null,"cmd":"ls"}}`:  "ls",
		`{"tool_name":"Bash","tool_input":{"command":"ls","cmd":"ls"}}`:  "ls",
		`{"tool_name":"Bash","tool_input":{"command":"ls","cmd":"rm"}}`:  "",
		`{"tool_name":"Bash","tool_input":{"command":["ls"]}}`:           "",
		`{"tool_name":"Bash","tool_input":{"command":"ls\u0000"}}`:       "",
		`{"tool_name":"Bash","tool_input":"ls"}`:                         "",
		`{"tool_name":1,"tool_input":{"command":"ls"}}`:                  "",
		`{"tool_name":"Bash","tool_input":{"command":"ls"}} {}`:          "",
		"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"\xff\"}}": "",
		`not json`: "",
	} {
		c, ok := Input{Payload: []byte(payload)}.Call()
		if ok != (want != "") || c.Command != want {
			t.Errorf("%q: %q, %v", payload, c.Command, ok)
		}
	}
}

func TestLineIsReadOnce(t *testing.T) {
	t.Parallel()
	bash := []byte(`{"tool_name":"Bash","tool_input":{"command":"ls ~/x"}}`)
	in := Input{Payload: bash, Env: []string{"HOME=/h/u"}, Shared: new(Shared)}
	file, err := in.Shared.File("ls ~/x")
	if err != nil {
		t.Fatal(err)
	}
	first := in.Line()
	if first.Unsure != "" || first.File != file || in.Line() != first {
		t.Fatalf("not kept: %q", first.Unsure)
	}
	other := in
	other.Env = []string{"HOME=/h/v"}
	if l := other.Line(); l == first || !l.Contains("/h/v/x") {
		t.Error("another HOME got the kept line")
	}
	other = in
	other.Payload = []byte(`{"tool_name":"Bash","tool_input":{"command":"rm x"}}`)
	if !other.Line().Mentions("rm") {
		t.Error("another payload got the kept line")
	}
	for _, payload := range []string{`{"tool_name":"Edit","tool_input":{}}`, `{"tool_name":"Bash","tool_input":{}}`, `x`} {
		if (Input{Payload: []byte(payload)}).Line().Unsure == "" {
			t.Errorf("%q: not unsure", payload)
		}
	}
}
