package dispatch

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// Gone, or a zombie awaiting its reaper.
func dead(pid string) bool {
	raw, err := os.ReadFile("/proc/" + pid + "/stat")
	if err != nil {
		return true
	}
	_, state, _ := strings.Cut(string(raw), ") ")
	return strings.HasPrefix(state, "Z")
}

func TestJoinTimerKillsMemberProcessGroups(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/hang.sh", "sleep 30 &\necho \"$$ $!\" >\"$PIDFILE\"\nwait\n")
	pidfile := filepath.Join(t.TempDir(), "pids")
	o := f.opts("claude", "PreToolUse", "hang.sh")
	o.Env = append(o.Env, "PIDFILE="+pidfile)

	old := joinGrace
	defer func() { joinGrace = old }()
	// Fires the timer about 3s in, well inside the member's own window.
	joinGrace = -(defaultEntryTimeout - defaultEntryMargin - 3*time.Second)
	o.Start = time.Now()
	d := f.dispatch(o, bashCall("ls"))

	if !d.Deny || !strings.Contains(d.Stderr, "did not finish before the entry deadline") {
		t.Fatalf("want the join-timer deny: %+v", d)
	}
	// An uncancelled member would hold the return for the whole of killWait.
	if took := time.Since(o.Start); took >= 3*time.Second+killWait {
		t.Fatalf("the member was not cancelled: %s", took)
	}
	raw, err := os.ReadFile(pidfile)
	if err != nil {
		t.Fatal(err)
	}
	pids := strings.Fields(string(raw))
	if len(pids) != 2 {
		t.Fatalf("pids: %q", raw)
	}
	for _, pid := range pids {
		if _, err := strconv.Atoi(pid); err != nil {
			t.Fatal(err)
		}
		for range 100 {
			if dead(pid) {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if !dead(pid) {
			t.Errorf("process %s of the member's group is still running", pid)
		}
	}
}
