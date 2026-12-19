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

const (
	rotationWait  = 5 * time.Second
	rotationRetry = 20 * time.Millisecond
)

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
			if rmErr := os.Remove(pidFile); (rmErr == nil || errors.Is(rmErr, os.ErrNotExist)) && os.Remove(dir) == nil {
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

// deadHolder is only asked about a stale lock, so a missing, empty or corrupt
// pid file means the holder crashed before recording itself.
func deadHolder(pidFile string) bool {
	holder, err := privateFile(pidFile, os.O_RDONLY)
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

func (l Log) rotate(current io.Reader, line []byte) error {
	next, err := os.CreateTemp(filepath.Dir(l.Path), ".ledger-*")
	if err != nil {
		return err
	}
	defer os.Remove(next.Name())
	defer next.Close()
	if err := writeLine(next, line); err != nil {
		return err
	}
	// A temporary hard link would leave an unsafe two-link active file
	// after a crash. Stage a private copy before replacing either name.
	previous, err := os.CreateTemp(filepath.Dir(l.Path), ".ledger-*")
	if err != nil {
		return err
	}
	defer os.Remove(previous.Name())
	defer previous.Close()
	if _, err := io.Copy(previous, current); err != nil {
		return err
	}
	if err := previous.Sync(); err != nil {
		return err
	}
	for i := l.Generations; i > 1; i-- {
		if err := os.Rename(l.Path+"."+strconv.Itoa(i-1), l.Path+"."+strconv.Itoa(i)); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	if err := os.Rename(previous.Name(), l.Path+".1"); err != nil {
		return err
	}
	if err := os.Rename(next.Name(), l.Path); err != nil {
		return err
	}
	return syncDir(l.Path)
}
