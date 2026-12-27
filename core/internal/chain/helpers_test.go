package chain

import (
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestNothingAHelperLeftRunsOn(t *testing.T) {
	var h Helpers
	defer h.Stop()
	out, err := h.Output(exec.Command("sh", "-c", "sleep 30 >/dev/null 2>&1 & echo $!"))
	pid := strings.TrimSpace(string(out))
	if err != nil || pid == "" {
		t.Fatalf("%q, %v", out, err)
	}
	for start := time.Now(); ; time.Sleep(20 * time.Millisecond) {
		state, _ := exec.Command("ps", "-o", "stat=", "-p", pid).Output()
		if s := strings.TrimSpace(string(state)); s == "" || strings.HasPrefix(s, "Z") {
			return
		}
		if time.Since(start) > 2*time.Second {
			_ = exec.Command("kill", pid).Run()
			t.Fatalf("process %s still runs", pid)
		}
	}
}
