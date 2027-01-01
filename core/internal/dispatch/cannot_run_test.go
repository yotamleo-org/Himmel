package dispatch

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type outcome struct {
	name, member, body, mode string
	broken                   bool
	deny                     bool
	text                     string
}

func checkOutcomes(t *testing.T, cases []outcome) {
	t.Helper()
	for _, c := range cases {
		for _, form := range []string{"alone", "chain"} {
			t.Run(c.name+" "+form, func(t *testing.T) {
				f := modeFixture(t, map[string]string{c.member: c.body})
				members := []string{c.member}
				if form == "chain" {
					members = append(members, "allow.sh")
				}
				o := f.withModes("config", c.mode, f.opts("claude", "PreToolUse", members...))
				o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=800")
				if c.broken {
					dir := t.TempDir()
					if err := os.WriteFile(filepath.Join(dir, "bash"), []byte("#!/nonexistent/interpreter\n"), 0o755); err != nil {
						t.Fatal(err)
					}
					o.Env[0] = "PATH=" + dir + ":" + os.Getenv("PATH")
				}
				d := f.dispatch(o, bashCall("ls"))
				if d.Deny != c.deny || !strings.Contains(d.Stderr, c.text) {
					t.Errorf("deny=%v stderr %q", d.Deny, d.Stderr)
				}
			})
		}
	}
}

func TestKilledOrUnstartedCheckRefuses(t *testing.T) {
	checkOutcomes(t, []outcome{
		{"killed", modeReader, "kill -KILL $$\n", "enforce", false, true, "signal killed"},
		{"killed in warn", modeReader, "kill -KILL $$\n", "warn", false, true, "signal killed"},
		{"shell cannot start", modeReader, "exit 0\n", "enforce", true, true, "could not be started"},
		{"exit 1", modeReader, "exit 1\n", "enforce", false, false, "exited rc=1"},
	})
}

func TestWatchdogWarnsOnItsExitAndTheClockOnly(t *testing.T) {
	checkOutcomes(t, []outcome{
		{"killed", "dog.sh", "kill -KILL $$\n", "enforce", false, true, "signal killed"},
		{"shell cannot start", "dog.sh", "exit 0\n", "enforce", true, true, "could not be started"},
		{"exit 1", "dog.sh", "exit 1\n", "enforce", false, false, "exited rc=1"},
		{"out of time", "dog.sh", "sleep 5\n", "enforce", false, false, "800ms window (ETIMEDOUT); a watchdog that cannot run warns"},
	})
}
