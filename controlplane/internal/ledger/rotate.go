package ledger

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const rotationRetry = 20 * time.Millisecond

// rotationWait is a variable so tests need not wait it out.
var rotationWait = 5 * time.Second

// F1's other writers coordinate rotations with mkdir rather than flock.
// Wait for a held lock; reclaim only a stale one with a dead or unrecorded holder.
func rotationLock(dir string) (func(), error) {
	pidFile := filepath.Join(dir, "pid")
	deadline := time.Now().Add(rotationWait)
	for {
		err := os.Mkdir(dir, 0700)
		if err == nil {
			break
		}
		if !os.IsExist(err) {
			return nil, err
		}
		info, statErr := os.Lstat(dir)
		if statErr == nil && !info.IsDir() {
			return nil, err
		}
		if statErr == nil && time.Since(info.ModTime()) > time.Minute && deadHolder(pidFile) {
			if reclaim(dir, info) {
				continue
			}
		}
		if time.Now().After(deadline) {
			return nil, err
		}
		time.Sleep(rotationRetry)
	}
	if err := os.WriteFile(pidFile, []byte(strconv.Itoa(os.Getpid())+"\n"), 0600); err != nil {
		os.Remove(dir)
		return nil, err
	}
	return func() { os.Remove(pidFile); os.Remove(dir) }, nil
}

// reclaim removes the stale lock that was observed, never a newer one. It
// renames first so the removal cannot hit a lock taken in the meantime.
func reclaim(dir string, observed os.FileInfo) bool {
	same := func(path string) bool {
		now, err := os.Lstat(path)
		return err == nil && os.SameFile(now, observed) && now.ModTime().Equal(observed.ModTime())
	}
	if !same(dir) {
		return false
	}
	stale := dir + ".stale." + strconv.Itoa(os.Getpid())
	if os.Rename(dir, stale) != nil {
		return false
	}
	if !same(stale) {
		os.Rename(stale, dir)
		return false
	}
	if err := os.Remove(filepath.Join(stale, "pid")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return false
	}
	return os.Remove(stale) == nil
}

// deadHolder is only asked about a stale lock, so a missing, empty or corrupt
// pid file means the holder crashed before recording itself.
func deadHolder(pidFile string) bool {
	// Other writers create the pid file under their own umask.
	holder, err := os.OpenFile(pidFile, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return errors.Is(err, os.ErrNotExist)
	}
	defer holder.Close()
	data, err := io.ReadAll(io.LimitReader(holder, 32))
	if err != nil {
		return false
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	return err != nil || pid <= 0 || syscall.Kill(pid, 0) == syscall.ESRCH
}

// rotate renames the active file, so rows a non-flock writer appends to it late
// survive. Appending to the new file never replaces one such a writer created.
func (l Log) rotate(line []byte) error {
	for i := l.Generations; i > 1; i-- {
		if err := os.Rename(l.Path+"."+strconv.Itoa(i-1), l.Path+"."+strconv.Itoa(i)); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	if err := os.Rename(l.Path, l.Path+".1"); err != nil {
		return err
	}
	f, err := privateFile(l.Path, os.O_CREATE|os.O_WRONLY|os.O_APPEND)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := writeLine(f, line); err != nil {
		return err
	}
	return syncDir(l.Path)
}
