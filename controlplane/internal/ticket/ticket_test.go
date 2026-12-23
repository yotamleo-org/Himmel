package ticket

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"himmel/controlplane/internal/memory/guardprompt"
	"himmel/controlplane/internal/memory/guardprompt/secretscan"
)

// fakeJira stands in for the repo's CLI behind the Runner seam.
type fakeJira struct {
	mu      sync.Mutex
	t       *testing.T
	dir     string
	bodies  map[string]string // key -> description
	labels  map[string]string // key -> labels
	creates int
	calls   int
	indexed bool   // search sees tickets
	mode    string // "", "lost", "presend", "partial"
	listErr error
}

func (f *fakeJira) run(_ context.Context, args ...string) (string, string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls++
	flag := func(name string) string { return args[slices.Index(args, name)+1] }
	switch args[0] {
	case "list":
		if f.listErr != nil {
			return "", "boom", f.listErr
		}
		if strings.Contains(flag("--jql"), "status") || strings.Contains(flag("--jql"), "project") {
			f.t.Error("search must cover all statuses")
		}
		var out strings.Builder
		for key, labels := range f.labels {
			want, _, _ := strings.Cut(labels, ",")
			if f.indexed && strings.Contains(flag("--jql"), `"`+want+`"`) {
				fmt.Fprintf(&out, "%s\tTask\tDone\ttitle\n", key)
			}
		}
		return out.String(), "", nil
	case "get":
		return args[1] + "\tTask\tDone\ttitle\n\n" + f.bodies[args[1]], "", nil
	case "create":
		// The record must be durable and private before Jira sees anything.
		paths, _ := filepath.Glob(filepath.Join(f.dir, "*.json"))
		if len(paths) != 1 {
			f.t.Errorf("records before create: %d", len(paths))
		} else if info, err := os.Stat(paths[0]); err != nil || info.Mode().Perm() != 0o600 {
			f.t.Error("send record is not mode 0600 before create")
		} else if data, _ := os.ReadFile(paths[0]); !strings.Contains(string(data), `"state":"sending"`) {
			f.t.Error("record is not sending at create")
		}
		if f.mode == "presend" {
			return "", "JIRA_API_TOKEN is not set. Add it.\n", errors.New("exit status 1")
		}
		body, err := os.ReadFile(flag("--desc-file"))
		if err != nil {
			f.t.Error(err)
		}
		f.creates++
		key := fmt.Sprintf("TEST-%d", f.creates)
		// Like markdownToAdf, join soft-wrapped lines.
		f.bodies[key], f.labels[key] = strings.ReplaceAll(string(body), "\n", " "), flag("--labels")
		switch f.mode {
		case "lost":
			return "", "Jira request timed out", errors.New("exit status 1")
		case "partial":
			return "", "jira: PARTIAL: Created " + key + " but link failed", errors.New("exit status 1")
		}
		return "Created " + key + "\n", "", nil
	}
	return "", "", errors.New("unexpected command")
}

func input() guardprompt.Input {
	const body, class = "Never print the contents of a dotenv file", "guardrail_candidate"
	return guardprompt.Input{ID: "profile/builtin/design#dotenv", Body: body, ClassifierVersion: "a5-v1", TemplateVersion: "a6-v1",
		Classification: guardprompt.Classification{Class: class, Suggestions: []int{0}, Sentences: []guardprompt.Sentence{
			{Text: body, Signals: []string{"S1", "S2"}, Score: 5, Intent: "secrets.read", Class: class}}}}
}

// renderer is the wiring serve uses: the real guardprompt over the current file.
func renderer(in *guardprompt.Input) Render {
	return func(context.Context) (Preview, error) {
		result, refusal := guardprompt.Render(*in)
		if refusal != nil {
			return Preview{}, refusal
		}
		tk, refusal := guardprompt.PreviewTicket(*in, "Prevent leaks", "Writes: guard and tests")
		if refusal != nil {
			return Preview{}, refusal
		}
		return Preview{MemoryID: in.ID, Prompt: result.Prompt, PromptDigest: result.PromptDigest, Title: tk.Title, Body: tk.Body}, nil
	}
}

func scan(text string) error {
	if refusal := secretscan.Check(text); refusal != nil {
		return refusal
	}
	return nil
}

type agentKey struct{}

func setup(t *testing.T) (*Service, *fakeJira, Render, *guardprompt.Input, string) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "guardrail-sends")
	jira := &fakeJira{t: t, dir: dir, indexed: true, bodies: map[string]string{}, labels: map[string]string{}}
	s := &Service{Dir: dir, Scan: scan, Jira: jira.run, Authorize: func(ctx context.Context) error {
		if ctx.Value(agentKey{}) != nil {
			return errors.New("agent token")
		}
		return nil
	}}
	in := input()
	render := renderer(&in)
	p, err := render(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return s, jira, render, &in, p.PromptDigest
}

var ctx = context.Background()

func TestLostReplyAndDelayedIndex(t *testing.T) {
	s, jira, render, in, digest := setup(t)
	jira.mode, jira.indexed = "lost", false
	rec, err := s.Confirm(ctx, digest, render)
	if !errors.Is(err, ErrPending) || rec.State != StateUnresolved || rec.Attempt != 1 {
		t.Fatalf("lost reply: %+v %v", rec, err)
	}
	// The memory field is cleared and serve restarts: the record still governs.
	in.Body = ""
	s = &Service{Dir: s.Dir, Scan: s.Scan, Jira: s.Jira, Authorize: s.Authorize}
	jira.mode = ""
	if _, err := s.Confirm(ctx, digest, render); !errors.Is(err, ErrPending) {
		t.Fatalf("confirm after lost reply: %v", err)
	}
	if rec, err := s.Reconcile(ctx, digest); !errors.Is(err, ErrPending) || rec.State != StateUnresolved {
		t.Fatalf("delayed index: %+v %v", rec, err)
	}
	jira.indexed = true
	rec, err = s.Reconcile(ctx, digest)
	if err != nil || rec.Ticket != "TEST-1" || rec.State != StateTicket || rec.BodySHA256 == "" {
		t.Fatalf("reconcile: %+v %v", rec, err)
	}
	if rec, err = s.Confirm(ctx, digest, render); err != nil || rec.Ticket != "TEST-1" || jira.creates != 1 {
		t.Fatalf("repeat confirm: %+v %v, creates %d", rec, err, jira.creates)
	}
}

func TestSerializedJobs(t *testing.T) {
	s, jira, render, _, digest := setup(t)
	jira.indexed = false // only the record can stop a second create
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			other := *s // a second Service on one directory shares the lock
			rec, err := other.Confirm(ctx, digest, render)
			if err != nil || rec.Ticket != "TEST-1" {
				t.Errorf("confirm: %+v %v", rec, err)
			}
		})
	}
	wg.Wait()
	if jira.creates != 1 {
		t.Fatalf("creates: %d", jira.creates)
	}
}

func TestRetryNeverForgets(t *testing.T) {
	s, jira, render, _, digest := setup(t)
	jira.mode, jira.indexed = "lost", false
	if _, err := s.Confirm(ctx, digest, render); !errors.Is(err, ErrPending) {
		t.Fatal(err)
	}
	// A refused override keeps both the uncertainty and the advanced number.
	jira.mode = "presend"
	rec, err := s.CreateAnyway(ctx, digest, 1, render)
	if !errors.Is(err, ErrPreSend) || rec.State != StateUnresolved || rec.Attempt != 2 {
		t.Fatalf("refused override: %+v %v", rec, err)
	}
	jira.mode = ""
	calls := jira.calls
	if _, err := s.Confirm(ctx, digest, render); !errors.Is(err, ErrPending) {
		t.Fatalf("confirm: %v", err)
	}
	if _, err := s.CreateAnyway(ctx, digest, 1, render); !errors.Is(err, ErrPending) {
		t.Fatalf("stale retry: %v", err)
	}
	// A refused preview or scan leaves the attempt unchanged.
	stale := input()
	stale.Body += " again"
	if rec, err := s.CreateAnyway(ctx, digest, 2, renderer(&stale)); !errors.Is(err, ErrStale) || rec.Attempt != 2 {
		t.Fatalf("stale preview: %+v %v", rec, err)
	}
	s.Scan = func(string) error { return errors.New("scanner down") }
	if rec, err := s.CreateAnyway(ctx, digest, 2, render); !errors.Is(err, ErrUnsafe) || rec.Attempt != 2 {
		t.Fatalf("scan: %+v %v", rec, err)
	}
	s.Scan = scan
	if jira.calls != calls || jira.creates != 1 {
		t.Fatalf("refusals reached Jira: %d creates", jira.creates)
	}
	rec, err = s.CreateAnyway(ctx, digest, 2, render)
	if err != nil || rec.Ticket != "TEST-2" || rec.Attempt != 3 {
		t.Fatalf("fresh override: %+v %v", rec, err)
	}
	if _, err := s.CreateAnyway(ctx, digest, 2, render); !errors.Is(err, ErrPending) || jira.creates != 2 {
		t.Fatalf("double press: %v, creates %d", err, jira.creates)
	}
}

func TestRefusalsSendNothing(t *testing.T) {
	agent := context.WithValue(ctx, agentKey{}, true)
	for name, tc := range map[string]struct {
		change func(*Service, *fakeJira, *guardprompt.Input)
		ctx    context.Context
		want   error
	}{
		"agent":        {nil, agent, ErrForbidden},
		"no authority": {func(s *Service, _ *fakeJira, _ *guardprompt.Input) { s.Authorize = nil }, ctx, ErrForbidden},
		"stale":        {func(_ *Service, _ *fakeJira, in *guardprompt.Input) { in.Body += "!" }, ctx, ErrStale},
		"secret":       {func(_ *Service, _ *fakeJira, in *guardprompt.Input) { in.Body += " sk-ant-sample" }, ctx, ErrUnsafe},
		"no scanner":   {func(s *Service, _ *fakeJira, _ *guardprompt.Input) { s.Scan = nil }, ctx, ErrUnsafe},
		"ticket scan": {func(s *Service, _ *fakeJira, _ *guardprompt.Input) {
			s.Scan = func(text string) error {
				if strings.HasPrefix(text, "## Impact") {
					return errors.New("hit")
				}
				return nil
			}
		}, ctx, ErrUnsafe},
		"search": {func(_ *Service, j *fakeJira, _ *guardprompt.Input) { j.listErr = errors.New("503") }, ctx, ErrPreSend},
	} {
		t.Run(name, func(t *testing.T) {
			s, jira, render, in, digest := setup(t)
			if tc.change != nil {
				tc.change(s, jira, in)
			}
			if _, err := s.Confirm(tc.ctx, digest, render); !errors.Is(err, tc.want) {
				t.Fatalf("got %v, want %v", err, tc.want)
			}
			if paths, _ := filepath.Glob(filepath.Join(s.Dir, "*.json")); jira.creates != 0 || len(paths) != 0 {
				t.Fatalf("creates %d, records %v", jira.creates, paths)
			}
		})
	}
	s, jira, render, _, digest := setup(t)
	if _, err := s.Reconcile(agent, digest); !errors.Is(err, ErrForbidden) {
		t.Fatal("agent reconciled")
	}
	if _, err := s.CreateAnyway(agent, digest, 1, render); !errors.Is(err, ErrForbidden) || jira.calls != 0 {
		t.Fatal("agent retried")
	}
}

func TestSendOutcomes(t *testing.T) {
	t.Run("first pre-send failure forgets", func(t *testing.T) {
		s, jira, render, _, digest := setup(t)
		jira.mode = "presend"
		if _, err := s.Confirm(ctx, digest, render); !errors.Is(err, ErrPreSend) {
			t.Fatal(err)
		}
		jira.mode = ""
		if rec, err := s.Confirm(ctx, digest, render); err != nil || rec.Attempt != 1 {
			t.Fatalf("%+v %v", rec, err)
		}
	})
	t.Run("partial keeps the key", func(t *testing.T) {
		s, jira, render, _, digest := setup(t)
		jira.mode = "partial"
		if rec, err := s.Confirm(ctx, digest, render); err != nil || rec.Ticket != "TEST-1" {
			t.Fatalf("%+v %v", rec, err)
		}
	})
	t.Run("search hit records without creating", func(t *testing.T) {
		s, jira, render, _, digest := setup(t)
		jira.labels["TEST-7"], jira.bodies["TEST-7"] = label(digest), "prompt_digest: "+digest[:12]
		jira.labels["TEST-8"], jira.bodies["TEST-8"] = label(digest), "prompt_digest: "+digest+"0 then prompt_digest: "+digest
		rec, err := s.Confirm(ctx, digest, render)
		if err != nil || rec.Ticket != "TEST-8" || jira.creates != 0 {
			t.Fatalf("%+v %v", rec, err)
		}
	})
	t.Run("crash left sending", func(t *testing.T) {
		s, jira, render, _, digest := setup(t)
		if err := s.save(Record{PromptDigest: digest, State: StateSending, Attempt: 1}, false); err != nil {
			t.Fatal(err)
		}
		rec, err := s.Confirm(ctx, digest, render)
		if !errors.Is(err, ErrPending) || rec.State != StateUnresolved || jira.calls != 0 {
			t.Fatalf("%+v %v", rec, err)
		}
	})
	t.Run("corrupt record refuses", func(t *testing.T) {
		s, jira, render, _, digest := setup(t)
		if err := s.save(Record{PromptDigest: digest, State: "gone"}, false); err != nil {
			t.Fatal(err)
		}
		if _, err := s.Confirm(ctx, digest, render); err == nil || jira.calls != 0 {
			t.Fatal("corrupt record was ignored")
		}
	})
	t.Run("cancelled request", func(t *testing.T) {
		s, _, render, _, digest := setup(t)
		cancelled, cancel := context.WithCancel(ctx)
		s.Authorize = func(context.Context) error { cancel(); return nil }
		run := s.Jira
		s.Jira = func(job context.Context, args ...string) (string, string, error) {
			if job.Err() != nil {
				t.Error("the job inherited the request's cancellation")
			}
			return run(job, args...)
		}
		if _, err := s.Confirm(cancelled, digest, render); err != nil {
			t.Fatal(err)
		}
	})
}

func TestDigestIsNotAPath(t *testing.T) {
	s, _, _, _, _ := setup(t)
	bad := "../" + fmt.Sprintf("%x", sha256.Sum256(nil))[3:]
	if _, err := s.Reconcile(ctx, bad); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
}

func TestCreateOutputClassification(t *testing.T) {
	for _, tc := range []struct {
		stderr string
		want   error
	}{
		{"JIRA_PROJECT_KEY is not set. Add it.", ErrPreSend},
		{"jira: warning: x\nerror: unknown option '--labels'", ErrPreSend},
		{"jira create refused, nothing was filed: TEST-9 is open", ErrPreSend},
		{"HTTP 500: upstream\nerror: gateway", ErrPending},
		{"error: socket hang up", ErrPending},
		{"jira: OUTCOME UNKNOWN: Created TEST-9 was not confirmed", ErrPending},
	} {
		s, _, render, _, digest := setup(t)
		run := s.Jira
		s.Jira = func(c context.Context, args ...string) (string, string, error) {
			if args[0] == "create" {
				return "", tc.stderr, errors.New("exit status 1")
			}
			return run(c, args...)
		}
		if _, err := s.Confirm(ctx, digest, render); !errors.Is(err, tc.want) {
			t.Errorf("%q: %v", tc.stderr, err)
		}
	}
}

func TestCLI(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	if _, _, err := CLI("index.js")(ctx, "list"); !errors.Is(err, ErrPreSend) {
		t.Fatalf("missing node: %v", err)
	}
}
