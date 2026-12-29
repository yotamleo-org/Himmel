package maincheckout

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

func speedCommands() map[string][]string {
	long := func(part string, n int) string { return strings.Repeat(part, n) }
	return map[string][]string{
		"plain": {
			"ls", "git status", "echo x > {ROOT}/wt/f", "touch {ROOT}/primary/f", "cat a | grep b", "cd {ROOT}/wt && ls", "git commit -m x",
			"cp a b", "sed -i s/a/b/ {ROOT}/primary/a.txt", "npm test",
		},
		"long": {
			long("echo x > {ROOT}/wt/f; ", 60), long("true && ", 100) + "touch {ROOT}/primary/f", "echo '" + long("a b; ", 1000) + "'",
			"cat <<EOF\n" + long("a line of text\n", 200) + "EOF", "echo " + long("word ", 1000), long("cd ..; ", 30) + "touch f",
			"echo " + long("$(", 6) + "ls" + long(")", 6), long("git status; ", 40), "touch " + long("f ", 300) + "{ROOT}/primary/f",
			"if true; then " + long("cp a b; ", 60) + "fi",
		},
	}
}

func speedCalls(b *testing.B, h *bench, kind string) []call {
	b.Helper()
	var out []call
	for _, cmd := range speedCommands()[kind] {
		in, err := json.Marshal(map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": cmd, "cwd": "{ROOT}/wt"}})
		if err != nil {
			b.Fatal(err)
		}
		out = append(out, h.call(b, testCase{Layout: "r9", In: string(in)}, 'd'))
	}
	return out
}

func BenchmarkCheck(b *testing.B) {
	needScript(b)
	h := newBench(b)
	for _, kind := range []string{"plain", "long"} {
		calls := speedCalls(b, h, kind)
		for who, ask := range map[string]func(call) string{
			"script": func(x call) string { return h.script(b, x) },
			"port":   h.port,
		} {
			b.Run(fmt.Sprintf("%s/%s", kind, who), func(b *testing.B) {
				before := cpuTime(b)
				for b.Loop() {
					for _, x := range calls {
						ask(x)
					}
				}
				b.ReportMetric(float64((cpuTime(b)-before).Microseconds())/1000/float64(b.N), "cpu-ms/op")
			})
		}
	}
}
