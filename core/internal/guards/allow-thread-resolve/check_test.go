package threadresolve

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

const example = `node plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --owner example --repo fixture --number 1 --thread-id PRRT_fixture --reason "fixed 1234567"`

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	world := testWorld(t)
	for _, c := range []scripttest.Case{
		{Name: "unrelated", Tool: "Bash", Input: "git status"},
		{Name: "unrelated Node", Tool: "Bash", Input: "node --version"},
		{Name: "mentions script", Tool: "Bash", Input: "printf plugins/himmel-gh/lib/thread-resolve-action-cli.mjs"},
		{Name: "empty", Tool: "Bash"},
		{Name: "parent path", Tool: "Bash", Input: strings.Replace(example, "node ", "node ../", 1)},
		{Name: "multiple lines", Tool: "Bash", Input: example + "\nprintf hello"},
	} {
		t.Run(c.Name, func(t *testing.T) {
			want := world.Shell(t, c, time.Minute)
			if want != (scripttest.Answer{}) {
				t.Fatalf("script gave a decision: %+v", want)
			}
			if got := world.Go(c); got != want {
				t.Fatalf("script %+v, Go %+v", want, got)
			}
		})
	}
}

func TestPossibleResolutionGoesToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{
		example,
		strings.Replace(example, "node ", "node @ROOT@/work/", 1),
		example + "\n",
	} {
		t.Run(command, func(t *testing.T) {
			got := world.Go(scripttest.Case{Tool: "Bash", Input: command})
			if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted Bash to check command, got %+v", got)
			}
		})
	}
}

func TestBashDecidesResolutionForAnchoredFixture(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	repo, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	fixture := filepath.Join(repo, cli)
	if err := os.MkdirAll(filepath.Dir(fixture), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(fixture, []byte("// inert fixture\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"init", "-q", "--template=", "-b", "main"},
		{"add", "--", cli},
		{"-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Fixture"},
	} {
		cmd := exec.Command("git", args...)
		cmd.Dir = repo
		cmd.Env = []string{
			"PATH=" + os.Getenv("PATH"), "HOME=" + repo,
			"GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
		}
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("fixture git %v: %v: %s", args, err, out)
		}
	}

	world := testWorld(t)
	command := strings.Replace(example, cli, fixture, 1)
	command = strings.Replace(command, "--owner example --repo fixture", "--owner yotamleo-org --repo Himmel", 1)
	c := scripttest.Case{Tool: "Bash", Input: command, Env: map[string]string{"HIMMEL_REPO": repo}}
	if got := world.Go(c); got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
		t.Fatalf("wanted Bash to check the anchored fixture, got %+v", got)
	}
	if got := world.Shell(t, c, time.Minute); got.Refuse || !strings.Contains(got.Message, `"permissionDecision":"allow"`) {
		t.Fatalf("Bash did not recognize the anchored fixture: %+v", got)
	}

	c.Input += "\nprintf hello"
	if want, got := world.Shell(t, c, time.Minute), world.Go(c); want != (scripttest.Answer{}) || want != got {
		t.Fatalf("wanted a neutral answer to the same call on multiple lines, script %+v, Go %+v", want, got)
	}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/allow-thread-resolve.sh")
	if err != nil {
		t.Fatal(err)
	}
	check := func(in guards.Input) (guards.Decision, error) {
		decision, err := Check(in)
		if decision.Stdout != "" {
			t.Errorf("Go wrote a hook decision: %q", decision.Stdout)
		}
		return decision, err
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: check, Runner: true})
}
