// Promise: Appends preserve complete private rows across concurrent writes and rotation.
package ledger

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func newLog(t *testing.T) Log {
	return Log{Path: filepath.Join(t.TempDir(), "quota-samples.jsonl"), MaxLineBytes: 128}
}

func contents(t *testing.T, path string) string {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode() != 0600 {
		t.Fatalf("%s mode %v", path, info.Mode())
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestAppend(t *testing.T) {
	l := newLog(t)
	row := `{"kind":"quota.sample", "used_cp":6400}`
	l.MaxLineBytes = len(row) + 1
	for range 2 {
		if err := l.Append([]byte(row)); err != nil {
			t.Fatal(err)
		}
	}
	if got := contents(t, l.Path); got != row+"\n"+row+"\n" {
		t.Fatalf("bytes changed: %q", got)
	}
	l.MaxLineBytes--
	if err := l.Append([]byte(row)); err == nil {
		t.Fatal("did not count LF")
	}
}

func TestRejectBeforeOpening(t *testing.T) {
	l := newLog(t)
	for _, s := range []string{"", "[]", "null", "{}\n", "{\r}", "{}\n{}", "{}{}", "{broken", "{\"x\":\"\xff\"}",
		`{"password":"canary","password":0}`, `{"nested":[{"api\u005fkey":"canary"}]}`, `{"text":"Bearer canary"}`,
		`{"access_token":"canary"}`, `{"model":"sk-ant-canary"}`} {
		if err := l.Append([]byte(s)); err == nil || strings.Contains(err.Error(), "canary") {
			t.Errorf("unsafe validation at length %d", len(s))
		}
	}
	if entries, err := os.ReadDir(filepath.Dir(l.Path)); err != nil || len(entries) != 0 {
		t.Fatal(entries, err)
	}
}

func TestUnsafeFiles(t *testing.T) {
	for _, kind := range []string{"permissive", "symlink", "hardlink", "fifo"} {
		t.Run(kind, func(t *testing.T) {
			l := newLog(t)
			target := l.Path + ".target"
			if err := os.WriteFile(target, []byte("{}\n"), 0600); err != nil {
				t.Fatal(err)
			}
			var err error
			switch kind {
			case "permissive":
				err = os.WriteFile(l.Path, []byte("{}\n"), 0644)
				if err == nil {
					err = os.Chmod(l.Path, 0644)
				}
			case "symlink":
				err = os.Symlink(target, l.Path)
			case "hardlink":
				err = os.Link(target, l.Path)
			case "fifo":
				err = syscall.Mkfifo(l.Path, 0600)
			}
			if err != nil {
				t.Fatal(err)
			}
			if l.Append([]byte("{}")) == nil {
				t.Fatal("unsafe append")
			}
			if _, err := l.Tail(1); err == nil {
				t.Fatal("unsafe read")
			}
			if contents(t, target) != "{}\n" {
				t.Fatal("target changed")
			}
		})
	}
}

func TestTailSkipsDamageAndRepairsBoundary(t *testing.T) {
	l := newLog(t)
	data := "{}\ninvalid\n" + strings.Repeat("x", 100000) + "\n{\"id\":1}\n{\"secret\":\"canary\"}\n{\"torn\":"
	if err := os.WriteFile(l.Path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	if rows, err := l.Tail(1); err != nil || fmt.Sprint(rows) != `[{"id":1}]` {
		t.Fatal(rows, err)
	}
	if err := l.Append([]byte(`{"id":2}`)); err != nil {
		t.Fatal(err)
	}
	if rows, err := l.Tail(2); err != nil || fmt.Sprint(rows) != `[{"id":1} {"id":2}]` {
		t.Fatal(rows, err)
	}
}

func TestRotation(t *testing.T) {
	l := newLog(t)
	l.MaxBytes = 6
	l.Generations = 2
	for _, s := range []string{"{}", "{}", "{ }", "{  }", "{}"} {
		if err := l.Append([]byte(s)); err != nil {
			t.Fatal(err)
		}
	}
	if contents(t, l.Path) != "{}\n" || contents(t, l.Path+".1") != "{  }\n" || contents(t, l.Path+".2") != "{ }\n" {
		t.Fatal("wrong rotation")
	}
	if _, err := os.Stat(l.Path + ".3"); !os.IsNotExist(err) {
		t.Fatal(err)
	}
	if err := l.Append([]byte(`{"id":1}`)); err == nil {
		t.Fatal("row exceeds file cap")
	}
}

func TestRotationLock(t *testing.T) {
	shortWait(t)
	l := newLog(t)
	l.MaxBytes = 3
	l.Generations = 1
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	dir := l.Path + ".rot.d"
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	pid := filepath.Join(dir, "pid")
	old := time.Now().Add(-2 * time.Minute)
	for _, id := range []int{os.Getpid(), 99999999} {
		if err := os.WriteFile(pid, fmt.Appendf(nil, "%d\n", id), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(dir, old, old); err != nil {
			t.Fatal(err)
		}
		err := l.Append([]byte("{}"))
		if (err == nil) != (id != os.Getpid()) {
			t.Fatal("rotation lock", id, err)
		}
	}
}

func TestRotationLockWithoutPID(t *testing.T) {
	shortWait(t)
	l := newLog(t)
	l.MaxBytes = 3
	l.Generations = 1
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	dir := l.Path + ".rot.d"
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := l.Append([]byte("{}")); err == nil {
		t.Fatal("reclaimed fresh lock")
	}
	old := time.Now().Add(-2 * time.Minute)
	if err := os.Chtimes(dir, old, old); err != nil {
		t.Fatal(err)
	}
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatal("lock left behind", err)
	}
}

func TestRotationLockWaits(t *testing.T) {
	l := newLog(t)
	l.MaxBytes = 18
	l.Generations = 2
	for _, s := range []string{`{"id":1}`, `{"id":2}`} {
		if err := l.Append([]byte(s)); err != nil {
			t.Fatal(err)
		}
	}
	dir := l.Path + ".rot.d"
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- l.Append([]byte(`{"id":4}`)) }()
	time.Sleep(100 * time.Millisecond)
	// The holder rotates, writes its own row and releases.
	if err := os.Rename(l.Path, l.Path+".1"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(l.Path, []byte("{\"id\":3}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if got := contents(t, l.Path+".1") + contents(t, l.Path); got != "{\"id\":1}\n{\"id\":2}\n{\"id\":3}\n{\"id\":4}\n" {
		t.Fatalf("lost row: %q", got)
	}
}

func TestConcurrentRotation(t *testing.T) {
	l := newLog(t)
	l.MaxBytes = 90
	l.Generations = 10
	var wg sync.WaitGroup
	for i := range 80 {
		wg.Go(func() {
			if err := l.Append(fmt.Appendf(nil, `{"i":%02d}`, i+10)); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	seen := map[string]bool{}
	for n := range 8 {
		path := l.Path
		if n > 0 {
			path += fmt.Sprintf(".%d", n)
		}
		data := contents(t, path)
		if len(data) != 90 {
			t.Fatal(len(data))
		}
		for _, line := range strings.Split(strings.TrimSuffix(data, "\n"), "\n") {
			seen[line] = true
		}
	}
	for i := 10; i < 90; i++ {
		if !seen[fmt.Sprintf(`{"i":%d}`, i)] {
			t.Fatal("lost row", i)
		}
	}
}

// An F1 writer that opened the active file before a rotation appends to that
// inode, past the size the rotator read.
func TestRotationKeepsLateAppends(t *testing.T) {
	l := newLog(t)
	l.MaxBytes = 3
	l.Generations = 1
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	late, err := os.OpenFile(l.Path, os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer late.Close()
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	if _, err := late.WriteString("{ }\n"); err != nil {
		t.Fatal(err)
	}
	if got := contents(t, l.Path+".1"); got != "{}\n{ }\n" {
		t.Fatalf("lost late row: %q", got)
	}
}

func TestRotationDoesNotRemoveDirectories(t *testing.T) {
	l := newLog(t)
	l.MaxBytes = 3
	l.Generations = 1
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(l.Path+".1", 0700); err != nil {
		t.Fatal(err)
	}
	if err := l.Append([]byte("{}")); err == nil {
		t.Fatal("replaced directory")
	}
	if contents(t, l.Path) != "{}\n" {
		t.Fatal("active changed")
	}
}

func TestAccessLabelIsNotACredential(t *testing.T) {
	l := newLog(t)
	if err := l.Append([]byte(`{"kind":"auth.health","access":"api_key","state":"ok"}`)); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{`{"credential":"canary"}`, `{"refreshToken":"canary"}`, `{"clientSecret":"canary"}`} {
		if err := l.Append([]byte(s)); err == nil {
			t.Error("accepted a credential")
		}
	}
	if strings.Contains(contents(t, l.Path), "canary") {
		t.Fatal("credential persisted")
	}
}

func shortWait(t *testing.T) {
	t.Helper()
	old := rotationWait
	rotationWait = 200 * time.Millisecond
	t.Cleanup(func() { rotationWait = old })
}

func staleRotationLock(t *testing.T, l Log) (string, os.FileInfo) {
	t.Helper()
	dir := l.Path + ".rot.d"
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-2 * time.Minute)
	if err := os.Chtimes(dir, old, old); err != nil {
		t.Fatal(err)
	}
	info, err := os.Lstat(dir)
	if err != nil {
		t.Fatal(err)
	}
	return dir, info
}

func TestMissingLineLimitIsAConfigError(t *testing.T) {
	l := newLog(t)
	l.MaxLineBytes = 0
	if err := l.Append([]byte("{}")); !errors.Is(err, errConfig) {
		t.Fatal(err)
	}
}

func TestReadablePIDFileIsReclaimed(t *testing.T) {
	shortWait(t)
	l := newLog(t)
	l.MaxBytes, l.Generations = 3, 1
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
	dir, observed := staleRotationLock(t, l)
	pid := filepath.Join(dir, "pid")
	if err := os.WriteFile(pid, []byte("99999999\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(pid, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(dir, observed.ModTime(), observed.ModTime()); err != nil {
		t.Fatal(err)
	}
	if err := l.Append([]byte("{}")); err != nil {
		t.Fatal(err)
	}
}

func TestReclaimLeavesANewerLock(t *testing.T) {
	l := newLog(t)
	dir, observed := staleRotationLock(t, l)
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if reclaim(dir, observed) {
		t.Fatal("reclaimed a newer lock")
	}
	if _, err := os.Lstat(dir); err != nil {
		t.Fatal(err)
	}
}

func TestAppendLockWaitIsBounded(t *testing.T) {
	shortWait(t)
	l := newLog(t)
	holder, err := os.OpenFile(l.Path+".lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer holder.Close()
	if err := syscall.Flock(int(holder.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- l.Append([]byte("{}")) }()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("appended under a held lock")
		}
	case <-time.After(2 * time.Second):
		syscall.Flock(int(holder.Fd()), syscall.LOCK_UN)
		<-done
		t.Fatal("append did not give up")
	}
}

func TestCountFieldsAreNotCredentials(t *testing.T) {
	l := newLog(t)
	for _, s := range []string{`{"input_token":5}`, `{"max_token":5}`, `{"note":"monkey=1"}`, `{"note":"task-runner-for-quota-samples"}`} {
		if err := l.Append([]byte(s)); err != nil {
			t.Error(s, err)
		}
	}
	for _, s := range []string{`{"bot_token":"canary"}`, `{"note":"APIKEY=canary"}`, `{"note":"?access_token=canary"}`,
		`{"note":"API_KEY=canary"}`, `{"note":"clientsecret=canary"}`, `{"note":"key=canary"}`, `{"note":"use xai-canary"}`} {
		if err := l.Append([]byte(s)); err == nil {
			t.Error("accepted", s)
		}
	}
}
