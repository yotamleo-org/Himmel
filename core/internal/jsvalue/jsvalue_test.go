package jsvalue

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"slices"
	"testing"
)

func TestWritesAsNode(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("needs node on PATH")
	}
	texts := []string{
		`{"b":1,"a":2}`, `{"a":1,"b":2,"a":3}`, `{"z":0,"10":1,"9":2,"01":3,"4294967295":4,"4294967294":5,"-1":6}`,
		`{ "a" : [ 1 , { "b" : [ ] } , { } ] , "c" : null }`, `[true,false,null,""]`, ` 7 `, `"x"`,
		`"a && b >> c < d"`, `"\u003c\u0026\/\""`, `"\b\f\n\r\t\u0000\u001f\u007f\u2028\u00e9"`, "\"\u2028\u2029\u007f\"",
		`"\ud83d\ude00"`, `"\ud83d"`, `"\ude00\ud83d"`, `"\ud83d\ud83d\ude00"`, `"\ud83dx\\"`, `"\uFFFD"`,
		`[1.0,1e3,-0,0.1,1e21,1e-7,123456789012345680000,9007199254740993,1e999,-1E+2,5e-324]`,
		`{"":1," ":2}`, `{`, `{} {}`, ``, "\ufeff{}", `{"a":1}` + "\n",
	}
	const driver = `const cases=JSON.parse(require("fs").readFileSync(0,"utf8"));
process.stdout.write(JSON.stringify(cases.map((c)=>{try{return JSON.stringify(JSON.parse(c))}catch(e){return null}})))`
	in, err := json.Marshal(texts)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("node", "-e", driver)
	cmd.Env = []string{"PATH=" + os.Getenv("PATH")}
	cmd.Stdin = bytes.NewReader(in)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%v %s", err, out)
	}
	var want []*string
	if err := json.Unmarshal(out, &want); err != nil || len(want) != len(texts) {
		t.Fatalf("%v %s", err, out)
	}
	for i, text := range texts {
		v, ok := Parse([]byte(text))
		if ok != (want[i] != nil) {
			t.Errorf("%q: read %v, node %v", text, ok, want[i] != nil)
		} else if ok && v.String() != *want[i] {
			t.Errorf("%q: %s, node %s", text, v, *want[i])
		}
	}
}

func TestSetKeepsTheOrder(t *testing.T) {
	v, _ := ParseObject([]byte(`{"b":{"x":1,"command":"old","y":2},"a":0}`))
	inner, _ := v.Get("b")
	before := inner
	inner.Set("command", String("a && b\n"))
	inner.Rename("x", "z")
	inner.Set("new", Bool(true))
	v.Set("b", inner)
	if got := v.String(); got != `{"b":{"z":1,"command":"a && b\n","y":2,"new":true},"a":0}` {
		t.Error(got)
	}
	if text, _ := before.Get("command"); text.String() != `"old"` || !slices.Equal(before.Keys(), []string{"x", "command", "y"}) {
		t.Errorf("the value read before is unchanged: %s", before)
	}
}
