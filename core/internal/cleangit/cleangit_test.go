package cleangit

import (
	"os"
	"os/exec"
	"testing"
)

func TestInheritedNamesAreGone(t *testing.T) {
	if os.Getenv("CLEANGIT_CHILD") != "" {
		for _, name := range names {
			if value, set := os.LookupEnv(name); set {
				t.Errorf("%s is still %q", name, value)
			}
		}
		return
	}
	cmd := exec.Command(os.Args[0], "-test.run=^TestInheritedNamesAreGone$")
	cmd.Env = append(os.Environ(), "CLEANGIT_CHILD=1")
	for _, name := range names {
		cmd.Env = append(cmd.Env, name+"=/another/repository")
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Errorf("%v\n%s", err, out)
	}
}
