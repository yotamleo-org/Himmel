package guardprompt

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"himmel/controlplane/internal/memory/guardprompt/secretscan"
)

func fixture() Input {
	const body = "Never print the contents of a dotenv file"
	const candidate = "guardrail_candidate"
	return Input{"profile/builtin/design#dotenv", body, Classification{candidate, []Sentence{
		{body, []string{"S1", "S2"}, 5, "secrets.read", candidate},
	}, []int{0}}, "a5-v1", "a6-v1"}
}

func mustRender(t *testing.T, in Input) Result {
	t.Helper()
	got, refusal := Render(in)
	if refusal != nil {
		t.Fatalf("refused clean input: %+v", *refusal)
	}
	return got
}

func TestPromptContract(t *testing.T) {
	in := fixture()
	got := mustRender(t, in)
	if again := mustRender(t, fixture()); got != again {
		t.Fatal("identical inputs produced different results")
	}
	if got.PromptDigest != fmt.Sprintf("%x", sha256.Sum256([]byte(got.Prompt))) {
		t.Fatal("wrong prompt digest")
	}
	for _, want := range []string{in.ID, in.Body, "S1, S2", "score 5", "intent secrets.read", "Target: Secret leaks",
		"block-read-secrets.sh", "detect-token-in-output.sh", "failing test first", "worktree", "ticket id in the commit",
		"[enforced: <name>]", "/pr-check", "only tightens", "never adds an allow rule",
		"attended ask", "unattended block plus a grant request", "family's enforcer table", "approval before merge"} {
		if !strings.Contains(got.Prompt, want) {
			t.Errorf("missing %q", want)
		}
	}
	// Pin both encodings, including the family and conventions digests.
	if got.InputsDigest != "e10d67db052f7c0da7e44f760b238e4d73683c4c9e6a70d85276ee370e498202" || got.PromptDigest != "eb32f3d5bbd05220ed11e13b0dc16ac7aa99d6eaf631093063d07e637bfe72bc" {
		t.Errorf("digest drift: inputs %s prompt %s", got.InputsDigest, got.PromptDigest)
	}
	for _, change := range []func(*Input){
		func(i *Input) { i.ID = "profile/custom/design#dotenv" },
		func(i *Input) { i.Body += "\r\n" },
		func(i *Input) { i.Classification.Sentences[0].Score++ },
		func(i *Input) { i.Classification.Suggestions = nil },
		func(i *Input) { i.ClassifierVersion += ".1" },
		func(i *Input) { i.TemplateVersion += ".1" },
	} {
		other := fixture()
		change(&other)
		next := mustRender(t, other)
		if next.InputsDigest == got.InputsDigest || next.PromptDigest == got.PromptDigest || next.Prompt == got.Prompt {
			t.Error("lost a rendering input")
		}
	}
}

func TestMixedTargets(t *testing.T) {
	in := fixture()
	in.Classification.Class = "mixed"
	for _, example := range []struct{ intent, want string }{
		{"approval.irreversible", "Approval gates + Destructive commands"},
		{"merge.gate", "Merge gates"}, {"main.protect", "block-edit-on-main, no-push-to-main"},
		{"egress.send", "egress matrix"}, {"", "No mapped intent"},
	} {
		in.Classification.Sentences = append(in.Classification.Sentences, Sentence{Intent: example.intent})
		if !strings.Contains(mustRender(t, in).Prompt, "Target: "+example.want) {
			t.Error(example.intent)
		}
	}
}

func TestTicketPreview(t *testing.T) {
	in := fixture()
	prompt := mustRender(t, in)
	got, refusal := PreviewTicket(in, "Prevent leaks", "Writes: guard and tests")
	if refusal != nil || got.Title != "Prevent leaks" {
		t.Fatal("clean ticket refused")
	}
	for _, part := range []string{"## Impact", "## What", "## Why", "## Plan\n" + prompt.Prompt, "## DoD", "## Proof", "## Agent detail", "prompt_digest: " + prompt.PromptDigest + "\n"} {
		if !strings.Contains(got.Body, part) {
			t.Errorf("ticket missing %q", part)
		}
	}
}

func TestRefusals(t *testing.T) {
	repeat := strings.Repeat
	for _, tc := range []struct{ pattern, secret string }{
		{"github", "ghp_" + repeat("a", 36)},
		{"github_pat", "github_pat_" + repeat("_", 82)},
		{"google_api", "AIzaSy" + repeat("-", 33)},
		{"google_oauth", "ya29." + "example"},
		{"anthropic", "sk-ant-" + "sample"},
		{"openai", "sk-" + repeat("z", 20)},
		{"xai", "xai-" + "sample"},
		{"aws", "AKIA" + repeat("0", 16)},
		{"slack", "xoxb-" + "000-example"},
		{"bearer", "Authorization: bEaReR example.token"},
		{"private_key", "-----BEGIN " + "RSA PRIVATE KEY-----"},
		{"assignment", "API_KEY=" + repeat("x", 16)},
		{"high_entropy", "ABCDEFGHIJKLMNOQRSTUVWXY" + "0123456789abcdef"},
	} {
		t.Run(tc.pattern, func(t *testing.T) {
			t.Parallel()
			in := fixture()
			in.Body += "\n" + tc.secret
			p, r := Render(in)
			if p != (Result{}) || r == nil || r.StatusCode() != 422 || *r != (secretscan.Refusal{Code: "secret_in_prompt", Pattern: tc.pattern, Line: 4}) {
				t.Fatal("expected only a pattern and prompt line 4")
			}
			data, err := json.Marshal(r)
			if err != nil || string(data) != fmt.Sprintf(`{"code":"secret_in_prompt","pattern":"%s","line":4}`, tc.pattern) || r.Error() != "secret_in_prompt" {
				t.Fatal("unsafe error response")
			}
			for _, args := range []struct {
				in            Input
				title, detail string
			}{
				{in, "title", "detail"}, {fixture(), tc.secret, "detail"}, {fixture(), "title", "detail\n" + tc.secret},
			} {
				ticket, r := PreviewTicket(args.in, args.title, args.detail)
				if ticket != (Ticket{}) || r == nil || r.Pattern != tc.pattern || r.Line < 1 || r.StatusCode() != 422 {
					t.Fatal("direct ticket or final ticket scan did not refuse safely")
				}
			}
		})
	}
}

func TestScanIncludesRenderedMetadata(t *testing.T) {
	for _, change := range []func(*Input){
		func(in *Input) { in.ID = "store#sk-ant-sample" },
		func(in *Input) { in.Classification.Sentences[0].Signals = []string{"sk-ant-sample"} },
		func(in *Input) { in.TemplateVersion = "sk-ant-sample" },
	} {
		in := fixture()
		change(&in)
		if p, r := Render(in); p != (Result{}) || r == nil || r.Pattern != "anthropic" {
			t.Fatal("metadata skipped the final scan")
		}
	}
}

func TestScannerFailure(t *testing.T) {
	in := fixture()
	in.Body += "\xff"
	p, r := Render(in)
	if p != (Result{}) || r == nil || r.StatusCode() != 422 || *r != (secretscan.Refusal{Code: "scanner_failed"}) {
		t.Fatal("prompt failed open")
	}
	got, r := PreviewTicket(fixture(), "title", "\xff")
	if got != (Ticket{}) || r == nil || r.Code != "scanner_failed" {
		t.Fatal("ticket failed open")
	}
}

func FuzzRender(f *testing.F) {
	f.Add("plain\r\ntext")
	f.Add("Authorization: Bearer synthetic")
	f.Add("\xff")
	f.Fuzz(func(t *testing.T, body string) {
		in := fixture()
		in.Body = body
		p, r := Render(in)
		if r != nil {
			if p != (Result{}) || r.StatusCode() != 422 {
				t.Fatal("leaky refusal")
			}
			return
		}
		if secretscan.Check(p.Prompt) != nil || !strings.Contains(p.Prompt, body) || mustRender(t, in) != p {
			t.Fatal("unsafe or unstable render")
		}
	})
}
