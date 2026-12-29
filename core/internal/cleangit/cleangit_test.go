package cleangit

import (
	"flag"
	"os"
	"os/exec"
	"slices"
	"strings"
	"testing"
)

func gitLocalNames(t *testing.T) []string {
	t.Helper()
	out, err := exec.Command("git", "rev-parse", "--local-env-vars").Output()
	if err != nil {
		t.Fatal(err)
	}
	local := strings.Fields(string(out))
	if len(local) == 0 {
		t.Fatal("git reported no repository-local variables")
	}
	return local
}

func TestNamesCoverGitLocalEnvironment(t *testing.T) {
	for _, name := range gitLocalNames(t) {
		if !slices.Contains(names, name) {
			t.Errorf("missing repository-local variable %s", name)
		}
	}
}

const runInherited = "-test.run=^TestInheritedNamesAreGone$"
const childChecked = "checked Git variables in child"

func TestInheritedNamesAreGone(t *testing.T) {
	if flag.Arg(0) == "cleangit-child" {
		if flag.NArg() == 1 {
			t.Fatal("no Git variables supplied to the child")
		}
		for _, name := range flag.Args()[1:] {
			if _, set := os.LookupEnv(name); set {
				t.Errorf("%s is still set", name)
			}
		}
		return
	}
	cmd := exec.Command(os.Args[0], runInherited, "--", "cleangit-child")
	cmd.Env = os.Environ()
	for _, name := range gitLocalNames(t) {
		cmd.Args = append(cmd.Args, name)
		cmd.Env = append(cmd.Env, name+"=/another/repository")
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	t.Logf("%s %d", childChecked, cmd.Process.Pid)
}

func TestInheritedChildFlagStillStartsChild(t *testing.T) {
	cmd := exec.Command(os.Args[0], runInherited, "-test.v")
	cmd.Env = append(os.Environ(), "CLEANGIT_CHILD=1")
	out, err := cmd.CombinedOutput()
	if err != nil || !strings.Contains(string(out), childChecked) {
		t.Fatalf("expected a child check with CLEANGIT_CHILD set (%v)\n%s", err, out)
	}
}
