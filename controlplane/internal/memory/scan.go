package memory

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"syscall"
)

// Source names one folder to scan. The fields mean what they mean in Store.
type Source struct {
	Scope              Scope
	Path, Key, Harness string
}

// Rejection is a note or scope folder that was refused without being read.
type Rejection struct {
	Path   string `json:"path"`
	Reason string `json:"reason"`
}

const (
	leavesStore = "symlink leaves the store or does not resolve"
	notRegular  = "not a regular file"
	unreadable  = "cannot be read"
)

// Scan reads the notes of each source and writes nothing. A missing Global or
// Profile folder is an empty store.
func Scan(sources ...Source) ([]Store, []Rejection, error) {
	var stores []Store
	var rejected []Rejection
	for _, src := range sources {
		if src.Path == "" {
			return nil, nil, fmt.Errorf("empty path for %s store", src.Scope)
		}
		store := Store{Scope: src.Scope, Path: filepath.ToSlash(filepath.Clean(src.Path)), Key: src.Key, Harness: src.Harness, Files: map[string]string{}}
		folder, err := storeFolder(store)
		if err != nil {
			return nil, nil, err
		}
		bad, err := readStore(store, folder)
		if err != nil {
			return nil, nil, err
		}
		stores = append(stores, store)
		rejected = append(rejected, bad...)
	}
	return stores, rejected, nil
}

// os.Root refuses any symlink that resolves outside the opened folder.
func readStore(store Store, folder string) ([]Rejection, error) {
	root, err := os.OpenRoot(store.Path)
	if errors.Is(err, fs.ErrNotExist) && store.Scope != Repo {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer func() { _ = root.Close() }()

	if store.Scope == Profile {
		// A linked scope folder could merge two profiles, so refuse every link.
		rel, err := filepath.Rel(store.Path, folder)
		if err != nil {
			return nil, err
		}
		rel = filepath.ToSlash(rel)
		for _, part := range []string{path.Dir(path.Dir(rel)), path.Dir(rel), rel} {
			info, err := root.Lstat(part)
			if errors.Is(err, fs.ErrNotExist) {
				return nil, nil
			}
			if err != nil {
				return nil, err
			}
			if !info.IsDir() {
				return []Rejection{{path.Join(store.Path, part), "scope folder is a link or not a folder"}}, nil
			}
		}
		sub, err := root.OpenRoot(rel)
		if err != nil {
			return nil, err
		}
		defer func() { _ = sub.Close() }()
		root = sub
	}

	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return nil, err
	}
	var rejected []Rejection
	for _, e := range entries {
		name := e.Name()
		if _, ok := noteSlug(name); !ok || e.IsDir() {
			continue
		}
		// Stat before open, so a device or a FIFO is never opened.
		info, err := root.Stat(name)
		reason := ""
		switch {
		case err != nil && e.Type()&fs.ModeSymlink != 0 && !errors.Is(err, fs.ErrPermission):
			reason = leavesStore
		case err != nil:
			reason = unreadable
		case !info.Mode().IsRegular():
			reason = notRegular
		}
		if reason == "" {
			// One bad note is named; it must not hide the rest.
			if data, err := readNote(root, name); err != nil {
				reason = unreadable
			} else {
				store.Files[name] = data
			}
		}
		if reason != "" {
			rejected = append(rejected, Rejection{path.Join(folder, name), reason})
		}
	}
	return rejected, nil
}

func readNote(root *os.Root, name string) (string, error) {
	// O_NONBLOCK: a FIFO swapped in after Stat must not hang the scan.
	f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", fmt.Errorf("%s: %s", name, notRegular)
	}
	data, err := io.ReadAll(f)
	return string(data), err
}
