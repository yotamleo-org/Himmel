package probe

import (
	"context"
	"errors"
	"go/parser"
	"go/token"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func cfg(t *testing.T) *Config {
	t.Helper()
	c, err := Default()
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestParsePercentCP(t *testing.T) {
	good := map[string]int{"0": 0, "100": 10000, "100.00": 10000, "80.01": 8001, "84.999": 8500, "62": 6200, "0.001": 1, "007.5": 750, "5.10": 510}
	for in, want := range good {
		got, err := ParsePercentCP(in, 0, 100)
		if err != nil || got != want {
			t.Errorf("%q = %d, %v; want %d", in, got, err, want)
		}
	}
	for _, in := range []string{"", "-1", "+1", "100.01", "101", "NaN", "Inf", "1e2", ".5", "5.", "1,5", "a", "9999999999999", " 5", "0x10"} {
		if _, err := ParsePercentCP(in, 0, 100); !errors.Is(err, ErrMalformed) {
			t.Errorf("%q accepted (err %v)", in, err)
		}
	}
}

func TestParseMicros(t *testing.T) {
	if n, err := ParseMicros("12.5"); err != nil || n != 12500000 {
		t.Fatalf("got %d %v", n, err)
	}
	if n, _ := ParseMicros("0.0000001"); n != 1 {
		t.Fatalf("round up: %d", n)
	}
	if _, err := ParseMicros("-1"); err == nil {
		t.Fatal("negative accepted")
	}
}

func TestConfigValidation(t *testing.T) {
	good := string(providersJSON)
	bad := map[string]string{
		"not json":      "{",
		"schema":        strings.Replace(good, `"schema": 1`, `"schema": 2`, 1),
		"util max":      strings.Replace(good, `"utilization_max": 100`, `"utilization_max": 0`, 1),
		"util min":      strings.Replace(good, `"utilization_min": 0`, `"utilization_min": 1`, 1),
		"body bytes":    strings.Replace(good, `"max_body_bytes": 1048576`, `"max_body_bytes": 0`, 1),
		"no providers":  `{"schema":1,"utilization_min":0,"utilization_max":100,"max_body_bytes":1,"providers":{}}`,
		"timeout zero":  strings.Replace(good, `"timeout_ms": 5000`, `"timeout_ms": 0`, 1),
		"timeout big":   strings.Replace(good, `"timeout_ms": 5000`, `"timeout_ms": 600000`, 1),
		"no bank":       strings.Replace(good, `"bank": "codex"`, `"bank": ""`, 1),
		"http no url":   strings.Replace(good, `"url": "https://openrouter.ai/api/v1/credits"`, `"url": ""`, 1),
		"bad method":    strings.Replace(good, `"method": "POST"`, `"method": "PUT"`, 1),
		"body on get":   strings.Replace(good, `"method": "POST",`, ``, 1),
		"bad transport": strings.Replace(good, `"transport": "stream"`, `"transport": "pigeon"`, 1),
		"no parser":     strings.Replace(good, `"codex"`, `"codexx"`, 1),
	}
	for name, doc := range bad {
		if _, err := LoadConfig([]byte(doc)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	c := cfg(t)
	if got := strings.Join(c.IDs(), ","); got != "claude-statusline,claude-usage,codex,gemini,openrouter" {
		t.Fatalf("ids %s", got)
	}
}

func one(t *testing.T, obs []Observation, window string) Observation {
	t.Helper()
	for _, o := range obs {
		if o.Window == window {
			return o
		}
	}
	t.Fatalf("no window %q in %+v", window, obs)
	return Observation{}
}

func stream(t *testing.T, id, body string) []Observation {
	t.Helper()
	obs, err := cfg(t).ProbeStream(context.Background(), id, strings.NewReader(body), 1000)
	if err != nil {
		t.Fatal(err)
	}
	return obs
}

func wantUnknown(t *testing.T, o Observation, r Reason) {
	t.Helper()
	if o.State != StateUnknown || o.Reason != r || o.UsedCP != 0 || o.RemainMic != 0 {
		t.Fatalf("want unknown/%s, got %+v", r, o)
	}
}

func TestClaudeStatusline(t *testing.T) {
	obs := stream(t, "claude-statusline", `{"rate_limits":{"five_hour":{"used_percentage":64.5,"resets_at":1700000000},"seven_day":{"used_percentage":"12","resets_at":"2023-11-14T22:13:20Z"}}}`)
	h := one(t, obs, Window5h)
	if h.State != StateOK || h.UsedCP != 6450 || h.ResetsAt != 1700000000 || h.Bank != "claude" || h.ObservedAt != 1000 {
		t.Fatalf("%+v", h)
	}
	if w := one(t, obs, WindowWeekly); w.UsedCP != 1200 || w.ResetsAt != 1700000000 {
		t.Fatalf("%+v", w)
	}
}

func TestClaudeStatuslineFailClosed(t *testing.T) {
	for _, body := range []string{`{"rate_limits":null}`, `{}`, `{"rate_limits":"x"}`} {
		obs := stream(t, "claude-statusline", body)
		wantUnknown(t, one(t, obs, Window5h), ReasonNoLimits)
		wantUnknown(t, one(t, obs, WindowWeekly), ReasonNoLimits)
	}
	for _, body := range []string{`not json`, `[1]`, `null`} {
		wantUnknown(t, one(t, stream(t, "claude-statusline", body), Window5h), ReasonMalformed)
	}
	// weekly-only: one window known, the other missing, never 0.
	obs := stream(t, "claude-statusline", `{"rate_limits":{"seven_day":{"used_percentage":3,"resets_at":5}}}`)
	wantUnknown(t, one(t, obs, Window5h), ReasonMissing)
	if one(t, obs, WindowWeekly).UsedCP != 300 {
		t.Fatal("weekly lost")
	}
	cases := map[string]Reason{
		`{"rate_limits":{"five_hour":{"used_percentage":101,"resets_at":1}}}`:     ReasonMalformed,
		`{"rate_limits":{"five_hour":{"used_percentage":-1,"resets_at":1}}}`:      ReasonMalformed,
		`{"rate_limits":{"five_hour":{"used_percentage":"1e1","resets_at":1}}}`:   ReasonMalformed,
		`{"rate_limits":{"five_hour":{"used_percentage":null,"resets_at":1}}}`:    ReasonMissing,
		`{"rate_limits":{"five_hour":{"used_percentage":true,"resets_at":1}}}`:    ReasonMissing,
		`{"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":"soon"}}}`:  ReasonMalformed,
		`{"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":[1]}}}`:     ReasonMalformed,
		`{"rate_limits":{"five_hour":"oops"}}`:                                    ReasonMalformed,
		`{"rate_limits":{"five_hour":null}}`:                                      ReasonMissing,
		`{"rate_limits":{"five_hour":{"used_percentage":"","resets_at":1}}}`:      ReasonMalformed,
		`{"rate_limits":{"five_hour":{"used_percentage":{"a":1},"resets_at":1}}}`: ReasonMissing,
	}
	for body, want := range cases {
		obs, err := cfg(t).ProbeStream(context.Background(), "claude-statusline", strings.NewReader(body), 1)
		if err != nil {
			t.Fatal(err)
		}
		if len(obs) == 0 {
			t.Fatalf("%s: no observations", body)
		}
		o := obs[0]
		if o.Window != Window5h {
			o = one(t, obs, Window5h)
		}
		if o.State != StateUnknown {
			t.Errorf("%s: got %+v", body, o)
			continue
		}
		if o.Reason != want {
			t.Errorf("%s: reason %s want %s", body, o.Reason, want)
		}
	}
}

func TestClaudeUsageAndCodex(t *testing.T) {
	c := cfg(t)
	h := &fakeDoer{status: 200, body: `{"five_hour":{"utilization":10.5,"resets_at":"2023-11-14T22:13:20Z"},"seven_day":{"utilization":20,"resets_at":null}}`}
	obs, err := c.ProbeHTTP(context.Background(), "claude-usage", h, nil, 7)
	if err != nil {
		t.Fatal(err)
	}
	if o := one(t, obs, Window5h); o.UsedCP != 1050 || o.ResetsAt != 1700000000 {
		t.Fatalf("%+v", o)
	}
	if o := one(t, obs, WindowWeekly); o.UsedCP != 2000 || o.ResetsAt != 0 {
		t.Fatalf("%+v", o)
	}
	wantUnknown(t, one(t, stream(t, "claude-statusline", `x`), Window5h), ReasonMalformed)

	cx := stream(t, "codex", `{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":41,"resetsAt":99},"secondary":{"usedPercent":7.25,"resetsAt":100}}}}`)
	if one(t, cx, Window5h).UsedCP != 4100 || one(t, cx, WindowWeekly).UsedCP != 725 {
		t.Fatalf("%+v", cx)
	}
	bare := stream(t, "codex", `{"rateLimits":{"primary":{"usedPercent":1,"resetsAt":1}}}`)
	if one(t, bare, Window5h).UsedCP != 100 {
		t.Fatal("bare")
	}
	wantUnknown(t, one(t, bare, WindowWeekly), ReasonMissing)
	wantUnknown(t, one(t, stream(t, "codex", `{"result":{"rateLimits":null}}`), Window5h), ReasonNoLimits)
	wantUnknown(t, one(t, stream(t, "codex", `[]`), Window5h), ReasonMalformed)
	// claude-usage with an array body
	h2 := &fakeDoer{status: 200, body: `[]`}
	obs, _ = c.ProbeHTTP(context.Background(), "claude-usage", h2, nil, 7)
	wantUnknown(t, one(t, obs, Window5h), ReasonMalformed)
}

func TestOpenRouter(t *testing.T) {
	c := cfg(t)
	run := func(body string) []Observation {
		obs, err := c.ProbeHTTP(context.Background(), "openrouter", &fakeDoer{status: 200, body: body}, nil, 5)
		if err != nil {
			t.Fatal(err)
		}
		return obs
	}
	o := one(t, run(`{"data":{"total_credits":110.5,"total_usage":"10.25"}}`), WindowCredit)
	if o.State != StateOK || o.RemainMic != 100250000 || o.Kind != KindUSDBalance {
		t.Fatalf("%+v", o)
	}
	if o := one(t, run(`{"data":{"total_credits":1,"total_usage":2}}`), WindowCredit); o.State != StateOK || o.RemainMic != 0 {
		t.Fatalf("overdrawn %+v", o)
	}
	wantUnknown(t, one(t, run(`{"data":{"total_credits":"x","total_usage":2}}`), WindowCredit), ReasonMalformed)
	wantUnknown(t, one(t, run(`{"data":{"total_credits":1}}`), WindowCredit), ReasonMissing)
	wantUnknown(t, one(t, run(`{"data":null}`), WindowCredit), ReasonMissing)
	wantUnknown(t, one(t, run(`nope`), WindowCredit), ReasonMalformed)
}

func TestHTTPRequestShape(t *testing.T) {
	c := cfg(t)
	send := func(id string) *http.Request {
		d := &fakeDoer{status: 200, body: "{}"}
		if _, err := c.ProbeHTTP(context.Background(), id, d, nil, 5); err != nil {
			t.Fatal(err)
		}
		return d.got
	}
	r := send("gemini")
	if r.Method != http.MethodPost || r.Header.Get("Content-Type") != "application/json" || r.Body == nil {
		t.Fatalf("gemini request %s %v", r.Method, r.Header)
	}
	if b, err := io.ReadAll(r.Body); err != nil || string(b) != "{}" {
		t.Fatalf("gemini body %q %v", b, err)
	}
	for _, id := range []string{"claude-usage", "openrouter"} {
		if r := send(id); r.Method != http.MethodGet || r.Body != nil || r.Header.Get("Content-Type") != "" {
			t.Fatalf("%s request %s %v", id, r.Method, r.Header)
		}
	}
}

func TestGemini(t *testing.T) {
	c := cfg(t)
	run := func(body string) []Observation {
		obs, err := c.ProbeHTTP(context.Background(), "gemini", &fakeDoer{status: 200, body: body}, nil, 5)
		if err != nil {
			t.Fatal(err)
		}
		return obs
	}
	obs := run(`{"buckets":[{"modelId":"gemini-pro","remainingFraction":0.8,"resetTime":"2023-11-14T22:13:20Z"},{"modelId":"gemini-flash","remainingFraction":"0.99999","resetTime":5},{"modelId":"a"},{"modelId":"b","remainingFraction":1.5},{"remainingFraction":0.5},"x",{"modelId":"c","remainingFraction":0.5,"resetTime":"bad"}]}`)
	if len(obs) != 7 {
		t.Fatalf("%d", len(obs))
	}
	if o := one(t, obs, "gemini-pro"); o.UsedCP != 2000 || o.ResetsAt != 1700000000 {
		t.Fatalf("%+v", o)
	}
	if o := one(t, obs, "gemini-flash"); o.UsedCP != 1 {
		t.Fatalf("%+v", o)
	}
	wantUnknown(t, one(t, obs, "a"), ReasonMissing)
	wantUnknown(t, one(t, obs, "b"), ReasonMalformed)
	wantUnknown(t, one(t, obs, "c"), ReasonMalformed)
	if o := one(t, obs[4:5], ""); o.Reason != ReasonMalformed {
		t.Fatalf("%+v", o)
	}
	over := run(`{"buckets":[{"modelId":"over","remainingFraction":"1.00009"}]}`)
	wantUnknown(t, one(t, over, "over"), ReasonMalformed)
	wantUnknown(t, one(t, run(`{"buckets":[]}`), ""), ReasonMissing)
	wantUnknown(t, one(t, run(`{}`), ""), ReasonMissing)
	wantUnknown(t, one(t, run(`7`), ""), ReasonMalformed)
}

type fakeDoer struct {
	status int
	body   string
	err    error
	block  bool
	got    *http.Request
}

func (f *fakeDoer) Do(r *http.Request) (*http.Response, error) {
	f.got = r
	if f.block {
		<-r.Context().Done()
		return nil, r.Context().Err()
	}
	if f.err != nil {
		return nil, f.err
	}
	return &http.Response{StatusCode: f.status, Body: io.NopCloser(strings.NewReader(f.body))}, nil
}

type fakeAuth struct{ err error }

func (a fakeAuth) Authorize(_ context.Context, id string, req *http.Request) error {
	if a.err != nil {
		return a.err
	}
	req.Header.Set("X-Test-Provider", id)
	return nil
}

func TestHTTPFailures(t *testing.T) {
	c := cfg(t)
	check := func(name string, d *fakeDoer, a Auth, want Reason) {
		t.Helper()
		obs, err := c.ProbeHTTP(context.Background(), "openrouter", d, a, 9)
		if err != nil {
			t.Fatal(err)
		}
		wantUnknown(t, one(t, obs, WindowCredit), want)
		if obs[0].ObservedAt != 9 {
			t.Errorf("%s: observed_at", name)
		}
	}
	check("500", &fakeDoer{status: 500, body: `{"data":{}}`}, nil, ReasonHTTPError)
	check("401", &fakeDoer{status: 401}, nil, ReasonHTTPError)
	check("204", &fakeDoer{status: 204}, nil, ReasonHTTPError)
	check("transport", &fakeDoer{err: errors.New("boom")}, nil, ReasonTransport)
	check("auth", &fakeDoer{status: 200}, fakeAuth{err: errors.New("no key")}, ReasonTransport)
	check("empty", &fakeDoer{status: 200, body: ""}, nil, ReasonMalformed)
	check("too big", &fakeDoer{status: 200, body: strings.Repeat("x", 1<<20+1)}, nil, ReasonMalformed)

	d := &fakeDoer{status: 200, body: `{"data":{"total_credits":2,"total_usage":1}}`}
	obs, _ := c.ProbeHTTP(context.Background(), "openrouter", d, fakeAuth{}, 1)
	if one(t, obs, WindowCredit).State != StateOK || d.got.Header.Get("X-Test-Provider") != "openrouter" {
		t.Fatal("auth not applied")
	}
	if _, ok := d.got.Context().Deadline(); !ok {
		t.Fatal("no deadline on request")
	}
}

func TestTimeouts(t *testing.T) {
	c := cfg(t)
	p := c.Providers["openrouter"]
	p.TimeoutMS = 1
	c.Providers["openrouter"] = p
	q := c.Providers["codex"]
	q.TimeoutMS = 1
	c.Providers["codex"] = q

	obs, _ := c.ProbeHTTP(context.Background(), "openrouter", &fakeDoer{block: true}, nil, 1)
	wantUnknown(t, one(t, obs, WindowCredit), ReasonTimeout)
	obs, _ = c.ProbeHTTP(context.Background(), "openrouter", &fakeDoer{err: context.DeadlineExceeded}, nil, 1)
	wantUnknown(t, one(t, obs, WindowCredit), ReasonTimeout)

	pr, pw := io.Pipe()
	defer pw.Close()
	obs, err := c.ProbeStream(context.Background(), "codex", pr, 1)
	if err != nil {
		t.Fatal(err)
	}
	wantUnknown(t, one(t, obs, Window5h), ReasonTimeout)
	if _, err := pw.Write([]byte("x")); !errors.Is(err, io.ErrClosedPipe) {
		t.Fatalf("a timed-out stream stays open: %v", err)
	}

	obs, _ = c.ProbeStream(context.Background(), "codex", errReader{}, 1)
	wantUnknown(t, one(t, obs, Window5h), ReasonTransport)
}

type errReader struct{}

func (errReader) Read([]byte) (int, error) { return 0, errors.New("broken pipe") }

func TestLookupErrors(t *testing.T) {
	c := cfg(t)
	if _, err := c.ProbeHTTP(context.Background(), "nope", &fakeDoer{}, nil, 1); err == nil {
		t.Error("unknown provider")
	}
	if _, err := c.ProbeHTTP(context.Background(), "codex", &fakeDoer{}, nil, 1); err == nil {
		t.Error("stream provider over http")
	}
	if _, err := c.ProbeStream(context.Background(), "openrouter", strings.NewReader("{}"), 1); err == nil {
		t.Error("http provider over stream")
	}
	// a request that cannot be built fails closed
	p := c.Providers["openrouter"]
	p.URL = "http://bad host/\x7f"
	c.Providers["openrouter"] = p
	obs, err := c.ProbeHTTP(context.Background(), "openrouter", &fakeDoer{}, nil, 1)
	if err != nil {
		t.Fatal(err)
	}
	wantUnknown(t, one(t, obs, WindowCredit), ReasonTransport)
}

// TestT11ImportGraph: probe never reaches telemetry, a database or the filesystem.
func TestT11ImportGraph(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil || len(files) == 0 {
		t.Fatal("no sources", err)
	}
	banned := []string{"telemetryread", "store/control", "database/sql", "os", "io/ioutil", "os/exec", "syscall", "unsafe"}
	checked := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		checked++
		fset := token.NewFileSet()
		af, err := parser.ParseFile(fset, f, nil, parser.ImportsOnly)
		if err != nil {
			t.Fatal(err)
		}
		for _, imp := range af.Imports {
			path := strings.Trim(imp.Path.Value, `"`)
			for _, b := range banned {
				if path == b || strings.HasSuffix(path, "/"+b) {
					t.Errorf("%s imports %s", f, path)
				}
			}
			if strings.Contains(path, ".") && !strings.HasPrefix(path, "himmel/controlplane/internal/") {
				t.Errorf("%s imports non-stdlib %s", f, path)
			}
		}
		src, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(src), "himmel-state"+".db") {
			t.Errorf("%s names the state database", f)
		}
	}
	if checked < 4 {
		t.Fatalf("only %d sources checked", checked)
	}
}
