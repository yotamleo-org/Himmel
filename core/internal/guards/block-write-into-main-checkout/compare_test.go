package maincheckout

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

var caseFiles = []string{"testdata/recorded.jsonl", "testdata/cases.jsonl"}

type oneCall struct {
	*testCase
	mode byte
}

func (c oneCall) String() string { return fmt.Sprintf("%s/%c", c.Name, c.mode) }

func callsOf(cases []testCase) []oneCall {
	var out []oneCall
	for i := range cases {
		for _, m := range cases[i].Modes {
			out = append(out, oneCall{&cases[i], byte(m)})
		}
	}
	return out
}

func allCalls(t testing.TB) []oneCall {
	t.Helper()
	_, err := exec.LookPath("shfmt")
	names := regexp.MustCompile(os.Getenv("MAINCHECKOUT_CASES"))
	var out []oneCall
	for _, file := range caseFiles {
		for _, c := range callsOf(readCases(t, file)) {
			if names.MatchString(c.String()) && (err == nil || c.Env["BWIMC_ENGINE"] == "") {
				out = append(out, c)
			}
		}
	}
	return out
}

func atMostFour(t testing.TB, b *bench, calls []oneCall, f func(oneCall, call)) {
	t.Helper()
	for _, c := range calls {
		b.root(t, c.Layout)
	}
	work := make(chan oneCall)
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			for c := range work {
				f(c, b.call(t, *c.testCase, c.mode))
			}
		})
	}
	for _, c := range calls {
		work <- c
	}
	close(work)
	wg.Wait()
}

// TestCases compares with the script's answers kept in the case files. They
// were taken on a Mac, where /tmp is a link and the locales are its own.
func TestCases(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("the kept answers are a Mac's; TestSameAnswerAsScript asks the script itself")
	}
	b := newBench(t)
	calls := allCalls(t)
	if testing.Short() {
		calls = every(calls, 10)
	}
	atMostFour(t, b, calls, func(c oneCall, x call) {
		got := b.port(x)
		if want := c.Want[string(c.mode)]; want != "fence" && short(got) != want {
			t.Errorf("%s: want %s, got %s\ninput  %s\nanswer %s", c, want, short(got), clip(c.text(), 700), clip(got, 900))
		}
	})
}

func every(calls []oneCall, n int) []oneCall {
	var out []oneCall
	for i := 0; i < len(calls); i += n {
		out = append(out, calls[i])
	}
	return out
}

func needScript(t testing.TB) {
	t.Helper()
	for _, name := range []string{"/bin/bash", "jq", "git"} {
		if _, err := exec.LookPath(name); err != nil {
			t.Skip(err)
		}
	}
}

func TestSameAnswerAsScript(t *testing.T) {
	needScript(t)
	b := newBench(t)
	mode := os.Getenv("MAINCHECKOUT_COMPARE")
	calls := allCalls(t)
	if mode == "" {
		calls = slices.DeleteFunc(every(calls, 60), func(c oneCall) bool { return len(c.text()) > 6000 })
	}
	var mu sync.Mutex
	wants := map[string]string{}
	differ := 0
	compare := func(c oneCall, x call) {
		want, got := noAnswer, b.port(x)
		if c.Want[string(c.mode)] != noAnswer {
			want = b.script(t, x)
		}
		mu.Lock()
		defer mu.Unlock()
		wants[c.String()] = short(want)
		if fromFence(want) {
			wants[c.String()] = "fence"
		}
		if got == noAnswer && want != noAnswer {
			t.Logf("%s: no answer in Go, the script runs", c)
			return
		}
		if got != want && !fromFence(want) {
			if differ++; differ <= 15 {
				t.Errorf("%s: layout %s, env %v, folder %s\ninput  %s\nscript %s\nport   %s", c, c.Layout, c.Env, c.Dir, clip(c.text(), 700), clip(want, 900), clip(got, 900))
			}
		}
	}
	alone := func(c oneCall) bool { return len(c.text()) > 15000 }
	atMostFour(t, b, slices.DeleteFunc(slices.Clone(calls), alone), compare)
	for _, c := range calls {
		if alone(c) {
			start := time.Now()
			compare(c, b.call(t, *c.testCase, c.mode))
			t.Logf("%s alone: %.1fs", c, time.Since(start).Seconds())
		}
	}
	t.Logf("%d calls compared, %d differ", len(calls), differ)
	if mode == "write" {
		for _, file := range caseFiles {
			writeWants(t, file, wants)
		}
	}
}

func fromFence(answer string) bool {
	return (strings.HasPrefix(answer, "2\n⛔ block-terminal-write-fence: ") || strings.HasPrefix(answer, "2\nblock-terminal-write-fence: ")) && !strings.Contains(answer, "refusing a write-shaped")
}

func writeWants(t *testing.T, file string, wants map[string]string) {
	t.Helper()
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	for _, c := range readCases(t, file) {
		if c.Want == nil {
			c.Want = map[string]string{}
		}
		for _, m := range c.Modes {
			if w, ok := wants[oneCall{&c, byte(m)}.String()]; ok {
				c.Want[string(m)] = w
			}
		}
		if err := enc.Encode(c); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(file, out.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func clip(s string, n int) string {
	if len(s) > n {
		return s[:n] + "…"
	}
	return s
}
