// Package ledger implements F1 log_append for derived JSONL history.
// Callers supply a private directory and non-secret event fields.
package ledger

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"syscall"
	"time"
	"unicode/utf8"
)

// Log holds the F1 registry limits. MaxLineBytes includes LF. Omit MaxBytes
// and Generations together for logs rotated by the fold.
type Log struct {
	Path         string
	MaxLineBytes int
	MaxBytes     int64
	Generations  int
}

var (
	errInvalid      = errors.New("invalid or sensitive ledger record")
	errUnsafe       = errors.New("unsafe ledger file")
	errConfig       = errors.New("invalid ledger limits")
	credentialField = regexp.MustCompile(`(?i)(secret|password|token|api[_-]?key|private[_-]?key|authorization|cookie|credentials?)$`)
	// Count fields end like a credential name but hold a number.
	countField = regexp.MustCompile(`(?i)^(input|output|max)[_-]?token$`)
	sensitive  = regexp.MustCompile(`(?i)bearer\s+|sk-ant-|\bsk-[a-z0-9_-]{20}|gh[opusr]_|github_pat_|AIzaSy|ya29\.|\bxai-|AKIA[A-Z0-9]{16}|-----BEGIN .*PRIVATE KEY-----|(?:\b|_|api|access|client)(?:key|token|secret|password)=\S+`)
)

// Check decoded strings, including escaped and duplicate keys, without
// rebuilding the event. S.2 replays must retain the exact original bytes.
func (l Log) valid(row []byte) bool {
	if len(row) >= l.MaxLineBytes || bytes.ContainsAny(row, "\r\n") || !utf8.Valid(row) || !json.Valid(row) || bytes.TrimSpace(row)[0] != '{' {
		return false
	}
	dec := json.NewDecoder(bytes.NewReader(row))
	dec.UseNumber()
	for {
		token, err := dec.Token()
		if err != nil {
			return err == io.EOF
		}
		if s, ok := token.(string); ok {
			// "api_key" is a legitimate access label, but never a safe field name.
			key := bytes.HasPrefix(bytes.TrimLeft(row[dec.InputOffset():], " \t"), []byte(":"))
			if key && credentialField.MatchString(s) && !countField.MatchString(s) || sensitive.MatchString(s) {
				return false
			}
		}
	}
}

func privateFile(path string, flags int) (*os.File, error) {
	f, err := os.OpenFile(path, flags|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err == nil {
		stat := info.Sys().(*syscall.Stat_t)
		if info.Mode() == 0600 && stat.Nlink == 1 && stat.Uid == uint32(os.Getuid()) {
			return f, nil
		}
		err = errUnsafe
	}
	f.Close()
	return nil, err
}

// Append writes one JSON object without a caller-supplied terminator.
// A stable sibling lock serializes writers even when rotation changes inodes.
func (l Log) Append(row []byte) error {
	if l.MaxLineBytes <= 0 || l.MaxBytes < 0 || l.Generations < 0 || (l.MaxBytes == 0) != (l.Generations == 0) {
		return errConfig
	}
	if !l.valid(row) || l.MaxBytes > 0 && int64(len(row)+1) > l.MaxBytes {
		return errInvalid
	}
	lock, err := privateFile(l.Path+".lock", os.O_CREATE|os.O_RDWR)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := flock(int(lock.Fd())); err != nil {
		return err
	}
	return l.write(row, false)
}

// flock waits for a holder that may itself be waiting out a rotation lock.
func flock(fd int) error {
	deadline := time.Now().Add(2 * rotationWait)
	for {
		err := syscall.Flock(fd, syscall.LOCK_EX|syscall.LOCK_NB)
		if err != syscall.EWOULDBLOCK || time.Now().After(deadline) {
			return err
		}
		time.Sleep(rotationRetry)
	}
}

// write appends row; rotating reports that the caller holds the rotation lock.
func (l Log) write(row []byte, rotating bool) error {
	f, err := privateFile(l.Path, os.O_CREATE|os.O_RDWR|os.O_APPEND)
	if err != nil {
		return err
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return err
	}
	line := make([]byte, 0, len(row)+2)
	if size > 0 {
		var last [1]byte
		if _, err := f.ReadAt(last[:], size-1); err != nil {
			return err
		}
		// Keep a torn write from swallowing the following event.
		if last[0] != '\n' {
			line = append(line, '\n')
		}
	}
	start := len(line)
	line = append(line, row...)
	line = append(line, '\n')
	if l.MaxBytes > 0 && size+int64(len(line)) > l.MaxBytes {
		if !rotating {
			unlock, err := rotationLock(l.Path + ".rot.d")
			if err != nil {
				return err
			}
			defer unlock()
			// Another writer may have rotated while we waited: measure again.
			return l.write(row, true)
		}
		return l.rotate(line[start:])
	}
	if err := writeLine(f, line); err != nil {
		return err
	}
	if size == 0 {
		return syncDir(l.Path)
	}
	return nil
}

func writeLine(f *os.File, line []byte) error {
	if _, err := f.Write(line); err != nil {
		return err
	}
	return f.Sync()
}

func syncDir(path string) error {
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

// Tail returns at most n complete, valid rows from the active file, oldest
// first. Discard overlong lines in bounded chunks, including a torn final row.
func (l Log) Tail(n int) ([]string, error) {
	if n <= 0 || l.MaxLineBytes <= 0 {
		return nil, errInvalid
	}
	f, err := privateFile(l.Path, os.O_RDONLY)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	reader := bufio.NewReaderSize(f, l.MaxLineBytes)
	var rows []string
	next := 0
	for {
		line, err := reader.ReadSlice('\n')
		oversized := err == bufio.ErrBufferFull
		for err == bufio.ErrBufferFull {
			_, err = reader.ReadSlice('\n')
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		if oversized || !l.valid(line[:len(line)-1]) {
			continue
		}
		if len(rows) < n {
			rows = append(rows, "")
		}
		rows[next] = string(line[:len(line)-1])
		next = (next + 1) % n
	}
	if len(rows) < n {
		return rows, nil
	}
	return append(rows[next:], rows[:next]...), nil
}
