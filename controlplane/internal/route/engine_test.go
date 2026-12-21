package route

import (
	"go/parser"
	"go/token"
	"io/fs"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
)

func admit(t *testing.T, e *Engine, q Request, id string) Result {
	t.Helper()
	r, err := e.Admit(q, id, owner)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func want(t *testing.T, name string, r Result, err error, verdict, word string) {
	t.Helper()
	if err != nil || r.Verdict != verdict || r.Word != word {
		t.Fatalf("%s: got %s/%s reason=%q err=%v, want %s/%s", name, r.Verdict, r.Word, r.Reason, err, verdict, word)
	}
}

func TestStdoutWords(t *testing.T) {
	words := []string{"PROCEED", "SKIPPED-BANK", "SKIPPED-FLEET", "NO-LAUNCH"}
	if !slices.Equal(table.StdoutWords, words) {
		t.Fatalf("stdout words = %v", table.StdoutWords)
	}
	for verdict, word := range table.VerdictWords {
		if !slices.Contains(words, word) {
			t.Fatalf("%s maps to %q", verdict, word)
		}
		if (word == "PROCEED") != (verdict == "ADMIT" || verdict == "ADMIT-WARN") {
			t.Fatalf("%s maps to %q", verdict, word)
		}
	}
	for _, v := range []string{"DELEGATE", "CLAUDE-FLOOR", "WAIT", "ASK", "LOCKED", "BUSY", "anything-new", "", "BANK-UNKNOWN", "BANK-STALE"} {
		if table.word(v) != "NO-LAUNCH" {
			t.Fatalf("%q launches as %s", v, table.word(v))
		}
	}
}

func TestChainWalk(t *testing.T) {
	w, e := newWorld(t)
	w.off["anthropic"] = true
	r := admit(t, e, req("build"), "a")
	want(t, "fallback", r, nil, "ADMIT", "PROCEED")
	if r.Target.Provider != "openai" || !slices.Equal(r.Trace, []string{"anthropic=provider_off", "openai=ADMIT"}) || len(r.Binding) == 0 {
		t.Fatalf("%+v", r)
	}
	w.off["openai"] = true
	want(t, "exhausted", admit(t, e, req("build"), "b"), nil, "WAIT", "NO-LAUNCH")

	w.off = map[string]bool{}
	w.used = map[string]int{"anthropic": 8500, "openai": 8500}
	c := w.chains["*/builder"]
	c.WhenExhausted = "refuse"
	w.chains["*/builder"] = c
	want(t, "dry", admit(t, e, req("build"), "c"), nil, "SKIPPED-BANK", "SKIPPED-BANK")

	w.used = map[string]int{}
	w.chains["himmel/builder"] = Chain{Ref: "repo", Steps: []Step{step(1, "openai", "sign_in", "gpt")}}
	if r = admit(t, e, req("build"), "d"); r.Target.Provider != "openai" {
		t.Fatalf("repo policy ignored: %+v", r)
	}
	for q, verdict := range map[*Request]string{
		{Repo: "himmel"}:               "request_incomplete",
		{Kind: "build"}:                "request_incomplete",
		{Kind: "nope", Repo: "himmel"}: "role_unresolved",
	} {
		want(t, verdict, admit(t, e, *q, "e"), nil, verdict, "NO-LAUNCH")
	}
	if _, ok := w.rows["e"]; ok {
		t.Fatal("an unresolved request wrote a row")
	}
}

func TestFilters(t *testing.T) {
	for name, tc := range map[string]struct {
		change func(*world)
		reason string
	}{
		"capability": {func(w *world) { w.floor = "top" }, "below_capability"},
		"egress":     {func(w *world) { w.denied["anthropic/code"], w.denied["openai/code"] = true, true }, "egress"},
		"account":    {func(w *world) { w.accounts = map[string]Account{} }, "unprovisioned"},
		"identity": {func(w *world) {
			for k, a := range w.accounts {
				a.Observed = "other"
				w.accounts[k] = a
			}
		}, "identity_mismatch"},
		"stale": {func(w *world) { w.now = 1000 + table.Seconds.HealthMaxAge + 1 }, "auth_stale"},
		"disabled": {func(w *world) {
			for k, a := range w.accounts {
				a.Active = false
				w.accounts[k] = a
			}
		}, "account_disabled"},
	} {
		w, e := newWorld(t)
		tc.change(w)
		r := admit(t, e, req("build"), "a")
		if r.Word != "NO-LAUNCH" || r.Reason != tc.reason {
			t.Fatalf("%s: %+v", name, r)
		}
	}
	w, e := newWorld(t)
	w.denied["openai/vault"], w.denied["anthropic/vault"] = true, true
	q := req("build")
	q.Corpus = nil
	want(t, "unresolved corpus", admit(t, e, q, "a"), nil, "WAIT", "NO-LAUNCH")
	if w.rows["a"].Reason != "corpus_unresolved" {
		t.Fatal(w.rows["a"].Reason)
	}
}

func TestCrossFamilyReview(t *testing.T) {
	for _, kind := range []string{"review", "critic-spec", "critic-plan", "judge"} {
		w, e := newWorld(t)
		q := req(kind)
		want(t, "no author", admit(t, e, q, "a"), nil, "author_unresolved", "NO-LAUNCH")
		q.AuthorFamily = "anthropic"
		if r := admit(t, e, q, "b"); r.Target.Provider != "openai" || r.Word != "PROCEED" {
			t.Fatalf("%s: %+v", kind, r)
		}
		// A policy cannot switch the rule off, and a same-family model behind
		// another vendor's access is still the same family.
		c := Chain{Ref: "same", CrossFamily: "off", Steps: []Step{step(1, "anthropic", "sign_in", "opus"), step(2, "antigravity", "sign_in", "opus"), step(3, "openai", "sign_in", "unknown")}}
		w.chains["*/reviewer"], w.chains["*/judge"] = c, c
		r := admit(t, e, q, "c")
		if r.Word != "NO-LAUNCH" || !slices.Equal(r.Trace, []string{"anthropic=same_family", "antigravity=same_family", "openai=model_unknown"}) {
			t.Fatalf("%s: %+v", kind, r)
		}
	}
	_, e := newWorld(t)
	q := req("build")
	q.AuthorFamily = "anthropic"
	if r := admit(t, e, q, "a"); r.Target.Provider != "anthropic" {
		t.Fatalf("builder is not a review role: %+v", r)
	}
	w, e := newWorld(t)
	c := w.chains["*/builder"]
	c.CrossFamily = "preferred"
	w.chains["*/builder"] = c
	if r := admit(t, e, q, "a"); r.Target.Provider != "openai" {
		t.Fatalf("preferred: %+v", r)
	}
	w.off["openai"] = true
	if r := admit(t, e, q, "b"); r.Target.Provider != "anthropic" {
		t.Fatalf("preferred falls back: %+v", r)
	}
	second := req("review")
	second.Slot, second.AuthorFamily = 2, "openai"
	w.chains["*/second_reviewer"] = Chain{Ref: "s", Steps: []Step{step(1, "grok", "sign_in", "grok")}}
	if r := admit(t, e, second, "c"); r.Target.Provider != "grok" {
		t.Fatalf("second reviewer: %+v", r)
	}
}

func handoff(t *testing.T, e *Engine, q Request, id string, binding []byte) Result {
	t.Helper()
	r, err := e.Handoff(id, owner, q, binding)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestLifecycle(t *testing.T) {
	w, e := newWorld(t)
	q := req("build")
	first := admit(t, e, q, "a")
	replay := admit(t, e, q, "a")
	if !replay.Replayed || replay.Word != "PROCEED" || replay.Binding != nil {
		t.Fatalf("replay: %+v", replay)
	}
	other := q
	other.Home = "/elsewhere"
	want(t, "reuse", admit(t, e, other, "a"), nil, "CONFLICT-REUSE", "NO-LAUNCH")

	r, err := e.Handoff("a", session, q, first.Binding)
	want(t, "foreign", r, err, "NOT-OWNER", "NO-LAUNCH")
	want(t, "unknown", handoff(t, e, q, "zz", first.Binding), nil, "UNKNOWN-DISPATCH", "NO-LAUNCH")
	grant := handoff(t, e, q, "a", first.Binding)
	want(t, "grant", grant, nil, "ADMIT", "PROCEED")
	if grant.Target != first.Target || w.rows["a"].State != "handed_off" {
		t.Fatalf("%+v %+v", grant, w.rows["a"])
	}
	if again := handoff(t, e, q, "a", first.Binding); !again.Replayed || again.Word != "PROCEED" {
		t.Fatalf("lost response: %+v", again)
	}
	want(t, "other binding", handoff(t, e, q, "a", []byte("{}")), nil, "ALREADY-HANDED-OFF", "NO-LAUNCH")
	r, err = e.Started("a", session, session)
	want(t, "started foreign", r, err, "NOT-OWNER", "NO-LAUNCH")
	w.dead[99] = true
	r, err = e.Started("a", owner, Proc{PID: 99, Start: 1})
	want(t, "started dead", r, err, "handed_off", "NO-LAUNCH")
	r, err = e.Started("a", owner, session)
	want(t, "started", r, err, "running", "NO-LAUNCH")
	want(t, "handoff running", handoff(t, e, q, "a", first.Binding), nil, "ALREADY-HANDED-OFF", "NO-LAUNCH")
	r, err = e.Abort("a", owner, "spawn_failed", true)
	want(t, "abort running", r, err, "running", "NO-LAUNCH")

	w.now += 3001
	if err := e.Sweep(); err != nil {
		t.Fatal(err)
	}
	if w.rows["a"].State != "overlong" || len(w.holds["a"]) != 0 {
		t.Fatalf("expiry: %+v", w.rows["a"])
	}
	w.dead[session.PID] = true
	if err := e.Sweep(); err != nil {
		t.Fatal(err)
	}
	if w.rows["a"].State != "ended" {
		t.Fatalf("owner gone: %+v", w.rows["a"])
	}
}

func TestHandoffRefusals(t *testing.T) {
	for name, tc := range map[string]struct {
		change  func(*world, *Request, *[]byte)
		verdict string
	}{
		"missing":  {func(_ *world, _ *Request, b *[]byte) { *b = nil }, "binding_unavailable"},
		"edited":   {func(_ *world, _ *Request, b *[]byte) { *b = []byte(`{}`) }, "binding_mismatch"},
		"home":     {func(_ *world, q *Request, _ *[]byte) { q.Home = "/elsewhere" }, "binding_mismatch"},
		"head":     {func(w *world, _ *Request, _ *[]byte) { w.head++ }, "policy_changed"},
		"receipt":  {func(w *world, _ *Request, _ *[]byte) { w.off["anthropic"] = true }, "receipt_mismatch"},
		"sign-out": {func(w *world, _ *Request, _ *[]byte) { delete(w.identity, "/launch/anthropic") }, "identity_mismatch"},
	} {
		w, e := newWorld(t)
		q := req("build")
		b := admit(t, e, q, "a").Binding
		tc.change(w, &q, &b)
		want(t, name, handoff(t, e, q, "a", b), nil, tc.verdict, "NO-LAUNCH")
		if w.rows["a"].State != "cancelled" || len(w.holds) != 0 {
			t.Fatalf("%s: %+v", name, w.rows["a"])
		}
	}
	// A refused replay of an issued grant is read-only.
	w, e := newWorld(t)
	q := req("build")
	b := admit(t, e, q, "a").Binding
	handoff(t, e, q, "a", b)
	w.head++
	want(t, "replay", handoff(t, e, q, "a", b), nil, "policy_changed", "NO-LAUNCH")
	if w.rows["a"].State != "handed_off" || len(w.holds["a"]) != 1 {
		t.Fatalf("%+v", w.rows["a"])
	}
}

func TestAbortAndSweep(t *testing.T) {
	w, e := newWorld(t)
	q := req("build")
	admit(t, e, q, "a")
	r, err := e.Abort("a", owner, "spawn_failed", false)
	want(t, "no fleet proof", r, err, "admitted", "NO-LAUNCH")
	r, err = e.Abort("a", session, "binding_unavailable", false)
	want(t, "foreign", r, err, "NOT-OWNER", "NO-LAUNCH")
	r, err = e.Abort("a", owner, "binding_unavailable", false)
	want(t, "abort", r, err, "cancelled", "NO-LAUNCH")
	want(t, "terminal handoff", handoff(t, e, q, "a", nil), nil, "cancelled", "NO-LAUNCH")

	b := admit(t, e, q, "b").Binding
	handoff(t, e, q, "b", b)
	r, err = e.Abort("b", owner, "binding_unavailable", false)
	want(t, "granted", r, err, "handed_off", "NO-LAUNCH")
	r, err = e.Abort("b", owner, "fleet_commit_refused", true)
	want(t, "fleet refused", r, err, "cancelled", "NO-LAUNCH")

	admit(t, e, q, "lapsed")
	admit(t, e, q, "orphan")
	o := w.rows["orphan"]
	o.Owner = Proc{PID: 66}
	w.rows["orphan"], w.dead[66] = o, true
	if err := e.Sweep(); err != nil || w.rows["orphan"].State != "cancelled" || w.rows["lapsed"].State != "admitted" {
		t.Fatal(err, w.rows["orphan"], w.rows["lapsed"])
	}
	w.now += table.Seconds.Handoff
	if err := e.Sweep(); err != nil || w.rows["lapsed"].State != "cancelled" || len(w.holds) != 0 {
		t.Fatal(err, w.rows["lapsed"])
	}

	w.now = 1000
	b = admit(t, e, q, "c").Binding
	handoff(t, e, q, "c", b)
	w.now += 3001
	if err := e.Sweep(); err != nil || w.rows["c"].State != "expired" {
		t.Fatal(err, w.rows["c"])
	}
}

func TestProviderRefusal(t *testing.T) {
	for _, tc := range []struct {
		cond    string
		prework bool
		verdict string
		reason  string
	}{
		{"rate_limited", true, "provider_refused", "rate_limited"},
		{"rate_limited", false, "account_refusal_ambiguous", "account_refusal_ambiguous"},
		{"", true, "account_refusal_ambiguous", ""},
	} {
		w, e := newWorld(t)
		q := req("build")
		b := admit(t, e, q, "a").Binding
		handoff(t, e, q, "a", b)
		if _, err := e.Started("a", owner, session); err != nil {
			t.Fatal(err)
		}
		w.cond = tc.cond
		r, err := e.Refused("a", owner, true, tc.prework)
		want(t, "alive session is read-only", r, err, "running", "NO-LAUNCH")
		w.dead[session.PID] = true
		// The sweep inside the verb ends the row first; the facts still land.
		r, err = e.Refused("a", owner, true, tc.prework)
		want(t, tc.verdict, r, err, tc.verdict, "NO-LAUNCH")
		if w.rows["a"].State != "ended" || w.rows["a"].Reason != tc.reason {
			t.Fatalf("%+v", w.rows["a"])
		}
		next := admit(t, e, q, "b")
		if ruledOut := tc.reason != ""; (next.Target.Provider == "openai") != ruledOut {
			t.Fatalf("retry memory: %+v", next)
		}
	}
}

func apiWorld(t *testing.T) (*world, *Engine, Request, []byte) {
	t.Helper()
	w, e := newWorld(t)
	s := step(1, "anthropic", "api_key", "opus")
	s.APIAccount = "A"
	w.chains["*/builder"] = Chain{Ref: "api", Steps: []Step{s}, WhenExhausted: "refuse"}
	q := req("build")
	r := admit(t, e, q, "a")
	want(t, "delegate", r, nil, "DELEGATE", "NO-LAUNCH")
	if w.rows["a"].State != "delegated" || w.rows["a"].Delegate != "A" || len(w.holds) != 0 || len(r.Binding) == 0 {
		t.Fatalf("%+v", w.rows["a"])
	}
	return w, e, q, r.Binding
}

func TestDelegation(t *testing.T) {
	w, e, q, b := apiWorld(t)
	want(t, "open", admit(t, e, q, "b"), nil, "delegation_open", "NO-LAUNCH")
	r, err := e.Claim("a", session, q, b)
	want(t, "foreign", r, err, "NOT-OWNER", "NO-LAUNCH")
	r, err = e.Claim("a", owner, q, []byte("{}"))
	want(t, "binding", r, err, "binding_mismatch", "NO-LAUNCH")
	claim, err := e.Claim("a", owner, q, b)
	want(t, "claim", claim, err, "CLAIMED", "NO-LAUNCH")
	if len(claim.Nonce) != 32 {
		t.Fatal(claim.Nonce)
	}
	r, err = e.Claim("a", owner, q, b)
	want(t, "twice", r, err, "ALREADY-CLAIMED", "NO-LAUNCH")
	r, err = e.Delegated("a", session)
	want(t, "not claimant", r, err, "NOT-CLAIMANT", "NO-LAUNCH")
	r, err = e.Delegated("a", owner)
	want(t, "pending", r, err, "PENDING", "NO-LAUNCH")
	exit := 11
	w.receipts["a.json"] = Receipt{Correlation: "a", Nonce: claim.Nonce, Phase: "result", Exit: &exit, LauncherPID: 5, LauncherStart: 6}
	r, err = e.Delegated("a", owner)
	want(t, "no auth file", r, err, "PENDING", "NO-LAUNCH")
	w.receipts["a.auth"] = Receipt{Correlation: "a", Nonce: claim.Nonce, Phase: "refused"}
	r, err = e.Delegated("a", owner)
	want(t, "refused_d2", r, err, "refused_d2", "NO-LAUNCH")
	r, err = e.Delegated("a", owner)
	want(t, "immutable", r, err, "refused_d2", "NO-LAUNCH")
	if r = admit(t, e, q, "c"); r.Reason != "api_account_dry" {
		t.Fatalf("%+v", r)
	}
}

func TestDelegationRecovery(t *testing.T) {
	w, e, q, b := apiWorld(t)
	w.now += table.Seconds.Handoff
	r, err := e.Claim("a", owner, q, b)
	want(t, "late claim", r, err, "DELEGATION-EXPIRED", "NO-LAUNCH")
	if err := e.Sweep(); err != nil || w.rows["a"].Outcome != "unclaimed" {
		t.Fatal(err, w.rows["a"])
	}

	w, e, q, b = apiWorld(t)
	if _, err := e.Claim("a", owner, q, b); err != nil {
		t.Fatal(err)
	}
	w.now += table.Seconds.AdmitWait + table.Seconds.RecoveryGrace
	if err := e.Sweep(); err != nil || w.rows["a"].Outcome != "lost" {
		t.Fatal(err, w.rows["a"])
	}
	if w.receipts["a.json"].Phase != "fenced" {
		t.Fatalf("no fence: %+v", w.receipts)
	}
	if r := admit(t, e, q, "b"); r.Reason != "api_delegation_lost" {
		t.Fatalf("%+v", r)
	}

	for name, change := range map[string]func(*Step, *Request){
		"no account": func(s *Step, _ *Request) { s.APIAccount = "" },
		"headless":   func(_ *Step, q *Request) { q.Flags = []string{"headless"} },
		"profile":    func(_ *Step, q *Request) { q.Profile = "chief" },
	} {
		w, e := newWorld(t)
		s := step(1, "anthropic", "api_key", "opus")
		s.APIAccount = "A"
		q := req("build")
		change(&s, &q)
		w.chains["*/builder"] = Chain{Ref: "api", Steps: []Step{s}}
		if r := admit(t, e, q, "a"); r.Reason != "delegate_shape" || r.Word != "NO-LAUNCH" {
			t.Fatalf("%s: %+v", name, r)
		}
	}
}

// The fence takes the authorization path even when no launcher ever started,
// and a claim repeats the filters a moved provider or egress rule can fail.
func TestDelegationFenceAndClaimFilters(t *testing.T) {
	w, e, q, b := apiWorld(t)
	if _, err := e.Claim("a", owner, q, b); err != nil {
		t.Fatal(err)
	}
	w.now += table.Seconds.AdmitWait + table.Seconds.RecoveryGrace
	if err := e.Sweep(); err != nil || w.receipts["a.auth"].Phase != "fenced" {
		t.Fatalf("no authorization fence: %v %+v", err, w.receipts)
	}

	w, e, q, b = apiWorld(t)
	w.off["anthropic"] = true
	r, err := e.Claim("a", owner, q, b)
	want(t, "provider off since admit", r, err, "policy_changed", "NO-LAUNCH")
}

func TestReplayedRefusalAndFingerprint(t *testing.T) {
	w, e := newWorld(t)
	w.used = map[string]int{"anthropic": 8500, "openai": 8500}
	c := w.chains["*/builder"]
	c.WhenExhausted = "refuse"
	w.chains["*/builder"] = c
	q := req("build")
	first, again := admit(t, e, q, "a"), admit(t, e, q, "a")
	if again.Word != first.Word || again.Verdict != "SKIPPED-BANK" || again.Reason != first.Reason || !again.Replayed {
		t.Fatalf("%+v then %+v", first, again)
	}
	one, two := q, q
	one.Flags, two.Flags = []string{"x", "y"}, []string{"y", "x"}
	if one.fingerprint() != two.fingerprint() {
		t.Fatal("flag order changes the fingerprint")
	}
}

// A late report cannot put a long-ended job into retry memory.
func TestLateRefusalIsReadOnly(t *testing.T) {
	w, e := newWorld(t)
	q := req("build")
	handoff(t, e, q, "a", admit(t, e, q, "a").Binding)
	if _, err := e.Started("a", owner, session); err != nil {
		t.Fatal(err)
	}
	w.dead[session.PID], w.cond = true, "rate_limited"
	if err := e.Sweep(); err != nil {
		t.Fatal(err)
	}
	w.now += table.Seconds.Handoff
	r, err := e.Refused("a", owner, true, true)
	want(t, "late", r, err, "ended", "NO-LAUNCH")
	if w.rows["a"].Reason != "" {
		t.Fatal(w.rows["a"].Reason)
	}
}

func TestUnknownQuotaVerdictAndRepeatReport(t *testing.T) {
	w, e := newWorld(t)
	c := w.chains["*/builder"]
	c.WhenExhausted = "refuse"
	w.chains["*/builder"] = c
	w.verdict = "BANK-STALE"
	want(t, "unknown quota verdict", admit(t, e, req("build"), "a"), nil, "quota_unknown", "NO-LAUNCH")

	w.verdict = ""
	q := req("build")
	q.Ticket = "second"
	handoff(t, e, q, "b", admit(t, e, q, "b").Binding)
	w.dead[session.PID] = true
	if _, err := e.Refused("b", owner, true, true); err != nil {
		t.Fatal(err)
	}
	w.cond = "rate_limited"
	r, err := e.Refused("b", owner, true, true)
	want(t, "second report", r, err, "handed_off", "NO-LAUNCH")
}

func TestCheck(t *testing.T) {
	w, e := newWorld(t)
	r, err := e.Check(req("build"), "openai", "sign_in", "gpt")
	want(t, "check", r, err, "ADMIT", "PROCEED")
	if len(w.rows)+len(w.holds) != 0 {
		t.Fatal("check wrote")
	}
	r, err = e.Check(req("build"), "grok", "sign_in", "grok")
	want(t, "outside", r, err, "target_not_in_policy", "NO-LAUNCH")
	fast, max := step(1, "openai", "sign_in", "gpt"), step(2, "openai", "sign_in", "gpt")
	fast.Depth, max.Depth = "fast", "max"
	floor := Step{Position: 3, Kind: "claude_floor", Provider: "anthropic", Access: "sign_in", Model: "opus", Enabled: true}
	w.chains["*/reviewer"] = Chain{Ref: "r", Steps: []Step{fast, max, floor}}
	q := req("review")
	q.AuthorFamily = "anthropic"
	r, err = e.Check(q, "openai", "sign_in", "gpt")
	want(t, "ambiguous", r, err, "target_ambiguous", "NO-LAUNCH")
	q.Depth = "max"
	r, err = e.Check(q, "openai", "sign_in", "gpt")
	want(t, "depth", r, err, "ADMIT", "PROCEED")
	q.Depth = ""
	r, err = e.Check(q, "anthropic", "sign_in", "opus")
	want(t, "floor", r, err, "CLAUDE-FLOOR", "NO-LAUNCH")
	w.off["openai"] = true
	want(t, "managed floor", admit(t, e, q, "f"), nil, "claude_floor_not_managed", "NO-LAUNCH")
}

func TestStoreAndPlatformRefusals(t *testing.T) {
	w, e := newWorld(t)
	w.lockErr = ErrLocked
	want(t, "locked", admit(t, e, req("build"), "a"), nil, "LOCKED", "NO-LAUNCH")
	w.lockErr, w.busyErr = nil, ErrBusy
	want(t, "busy", admit(t, e, req("build"), "a"), nil, "BUSY", "NO-LAUNCH")
	w.busyErr = fs.ErrClosed
	if r, err := e.Admit(req("build"), "a", owner); err == nil || r.Word != "NO-LAUNCH" {
		t.Fatal(r, err)
	}
	w.busyErr, e.Platform = nil, "darwin"
	want(t, "darwin", admit(t, e, req("build"), "a"), nil, "UNSUPPORTED-PLATFORM", "NO-LAUNCH")
	if len(w.rows) != 0 {
		t.Fatal("refusals wrote rows")
	}
}

func TestConcurrentAdmitAndClaim(t *testing.T) {
	w, e := newWorld(t)
	w.used = map[string]int{"anthropic": 8400, "openai": 8400}
	w.off["openai"] = true
	count := func(n int, fn func(int) string) map[string]int {
		var wg sync.WaitGroup
		var mu sync.Mutex
		got := map[string]int{}
		for i := range n {
			wg.Add(1)
			go func() {
				defer wg.Done()
				v := fn(i)
				mu.Lock()
				defer mu.Unlock()
				got[v]++
			}()
		}
		wg.Wait()
		return got
	}
	got := count(20, func(i int) string {
		r, _ := e.Admit(req("build"), "d"+strconv.Itoa(i), owner)
		return r.Word
	})
	if got["PROCEED"] != 1 || got["NO-LAUNCH"] != 19 {
		t.Fatal(got)
	}
	w, e, q, b := apiWorld(t)
	got = count(20, func(int) string {
		r, _ := e.Claim("a", owner, q, b)
		return r.Verdict
	})
	if got["CLAIMED"] != 1 || got["ALREADY-CLAIMED"] != 19 || len(w.rows) != 1 {
		t.Fatal(got)
	}
}

func TestResilience(t *testing.T) {
	w, _ := newWorld(t)
	a, o, g := step(1, "anthropic", "sign_in", "opus"), step(2, "openai", "sign_in", "gpt"), step(3, "grok", "sign_in", "grok")
	if gaps := ResilienceGaps([]Slot{{"builder", []Step{a, o, g}}}, w); len(gaps) != 0 {
		t.Fatal(gaps)
	}
	named := g
	named.NamedOnly = true
	for name, steps := range map[string][]Step{
		"two":        {a, o},
		"named only": {a, o, named},
		"one family": {a, step(2, "antigravity", "sign_in", "opus"), o},
	} {
		if len(ResilienceGaps([]Slot{{name, steps}}, w)) == 0 {
			t.Fatal(name)
		}
	}
}

// Only ready.go, which predates the engine, may reach beyond the standard
// library; and nothing outside this directory calls into the package.
func TestImportGraph(t *testing.T) {
	root := filepath.Join("..", "..")
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return err
		}
		f, err := parser.ParseFile(token.NewFileSet(), path, nil, parser.ImportsOnly)
		if err != nil {
			return err
		}
		// Subpackages of the engine may import it; only the engine's own
		// directory is held to the standard library.
		dir, home := filepath.Dir(path), filepath.Join(root, "internal", "route")
		inside := dir == home
		for _, spec := range f.Imports {
			name, _ := strconv.Unquote(spec.Path.Value)
			if !inside && !strings.HasPrefix(dir, home+string(filepath.Separator)) && name == "himmel/controlplane/internal/route" {
				t.Errorf("%s calls the engine", path)
			}
			first, _, _ := strings.Cut(name, "/")
			foreign := first == "himmel" || strings.Contains(first, ".")
			io := name == "os/exec" || name == "database/sql" || name == "net" || strings.HasPrefix(name, "net/")
			if inside && d.Name() != "ready.go" && (foreign || io) {
				t.Errorf("%s imports %s", path, name)
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
