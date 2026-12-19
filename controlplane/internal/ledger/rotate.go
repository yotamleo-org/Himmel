package ledger

import (
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// F1's other writers coordinate rotations with mkdir rather than flock.
// Reclaim only a stale lock with a demonstrably dead holder.
func rotationLock(dir string) (func(), error) {
	pidFile := filepath.Join(dir, "pid")
	if err := os.Mkdir(dir, 0700); err != nil {
		info, statErr := os.Lstat(dir)
		if !os.IsExist(err) || statErr != nil || !info.IsDir() || time.Since(info.ModTime()) <= time.Minute {
			return nil, err
		}
		holder, openErr := privateFile(pidFile, os.O_RDONLY)
		if openErr != nil {
			return nil, openErr
		}
		data, readErr := io.ReadAll(io.LimitReader(holder, 32))
		holder.Close()
		pid, parseErr := strconv.Atoi(strings.TrimSpace(string(data)))
		if readErr != nil || parseErr != nil || pid <= 0 || syscall.Kill(pid, 0) != syscall.ESRCH {
			return nil, err
		}
		if err := os.Remove(pidFile); err != nil {
			return nil, err
		}
		if err := os.Remove(dir); err != nil {
			return nil, err
		}
		if err := os.Mkdir(dir, 0700); err != nil {
			return nil, err
		}
	}
	if err := os.WriteFile(pidFile, []byte(strconv.Itoa(os.Getpid())+"\n"), 0600); err != nil {
		os.Remove(dir)
		return nil, err
	}
	return func() { os.Remove(pidFile); os.Remove(dir) }, nil
}

func (l Log) rotate(current io.Reader, line []byte) error {
	unlock, err := rotationLock(l.Path + ".rot.d")
	if err != nil {
		return err
	}
	defer unlock()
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
