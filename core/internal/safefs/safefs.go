// Package safefs reads and publishes the small control files the core trusts.
package safefs

import (
	"bytes"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
)

const maxControlFile = 8 << 20

var ErrUnsafe = errors.New("unsafe control file")

// ReadFile reads dir/name only when dir is a real directory, name is a
// regular file and not a link, and the opened file is the one both checks
// saw. A missing dir or name returns an error wrapping fs.ErrNotExist.
func ReadFile(dir, name string) ([]byte, error) {
	parent, err := os.Lstat(dir)
	if err != nil {
		return nil, err
	}
	if !parent.IsDir() {
		return nil, fmt.Errorf("%w: %s is not a directory", ErrUnsafe, dir)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	defer func() { _ = root.Close() }()
	if opened, statErr := root.Stat("."); statErr != nil || !os.SameFile(parent, opened) {
		return nil, fmt.Errorf("%w: %s changed while it was opened", ErrUnsafe, dir)
	}
	before, err := root.Lstat(name)
	if err != nil {
		return nil, err
	}
	if !before.Mode().IsRegular() {
		return nil, fmt.Errorf("%w: %s is not a regular file", ErrUnsafe, filepath.Join(dir, name))
	}
	f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	if opened, statErr := f.Stat(); statErr != nil || !os.SameFile(before, opened) {
		return nil, fmt.Errorf("%w: %s changed while it was opened", ErrUnsafe, filepath.Join(dir, name))
	}
	body, err := io.ReadAll(io.LimitReader(f, maxControlFile+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxControlFile {
		return nil, fmt.Errorf("%w: %s is over %d bytes", ErrUnsafe, filepath.Join(dir, name), maxControlFile)
	}
	if current, statErr := os.Lstat(dir); statErr != nil || !os.SameFile(parent, current) {
		return nil, fmt.Errorf("%w: parent changed", ErrUnsafe)
	}
	if current, statErr := root.Lstat(name); statErr != nil || !os.SameFile(before, current) {
		return nil, fmt.Errorf("%w: file changed", ErrUnsafe)
	}
	return body, nil
}

// ReadPath is ReadFile on a path's directory and base name.
func ReadPath(path string) ([]byte, error) {
	return ReadFile(filepath.Dir(path), filepath.Base(path))
}

// Missing reports whether err means the file or its directory is absent.
func Missing(err error) bool {
	return errors.Is(err, fs.ErrNotExist)
}

// Publish writes body to path through an exclusively created temporary file
// that already carries mode before the rename, then reads it back.
func Publish(path string, body []byte, mode os.FileMode) error {
	suffix := make([]byte, 8)
	if _, err := rand.Read(suffix); err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.tmp-%x", path, suffix)
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600) //nolint:gosec // G304: exclusive temporary sibling of a validated record.
	if err != nil {
		return err
	}
	cleanup := func(err error) error {
		_ = f.Close()
		_ = os.Remove(tmp)
		return err
	}
	if _, writeErr := f.Write(body); writeErr != nil {
		return cleanup(writeErr)
	}
	if syncErr := f.Sync(); syncErr != nil {
		return cleanup(syncErr)
	}
	if chmodErr := f.Chmod(mode); chmodErr != nil {
		return cleanup(chmodErr)
	}
	if closeErr := f.Close(); closeErr != nil {
		_ = os.Remove(tmp)
		return closeErr
	}
	if renameErr := os.Rename(tmp, path); renameErr != nil {
		_ = os.Remove(tmp)
		return renameErr
	}
	got, err := ReadPath(path)
	if err != nil {
		return fmt.Errorf("reading back %s: %w", path, err)
	}
	if !bytes.Equal(got, body) {
		return fmt.Errorf("%s changed after it was published", path)
	}
	return nil
}
