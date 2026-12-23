// Package pathfence resolves guard targets without changing directories,
// invoking git or consulting the caller's git environment.
package pathfence

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

//go:embed limits.json
var limitsJSON []byte

var limits = func() (l struct {
	MaxSymlinkHops int `json:"max_symlink_hops"`
}) {
	if err := json.Unmarshal(limitsJSON, &l); err != nil {
		panic(err)
	}
	return l
}()

// Lexical resolves a shell path against an absolute working directory without
// touching the filesystem. Use Resolve on the original input for physical paths.
func Lexical(cwd, path string) (string, error) {
	p, err := absolute(cwd, path)
	if err != nil {
		return "", err
	}
	return filepath.Clean(p), nil
}

func absolute(cwd, path string) (string, error) {
	if path == "" || strings.IndexByte(path, 0) >= 0 {
		return "", os.ErrInvalid
	}
	if filepath.IsAbs(path) {
		return path, nil
	}
	if !filepath.IsAbs(cwd) {
		return "", os.ErrInvalid
	}
	// Join would discard .. components before resolving symlinks.
	return cwd + "/" + path, nil
}

// Resolve follows symlinks (including dangling targets) and preserves missing
// tails for prospective writes. With followFinal false, an operation on a
// directory entry keeps its name. A trailing slash still follows the link.
func Resolve(cwd, path string, followFinal bool) (string, error) {
	p, err := absolute(cwd, path)
	if err != nil {
		return "", err
	}
	dir := "/"
	hops := 0
	for p != "" {
		part, rest, more := strings.Cut(p, "/")
		p = rest
		switch part {
		case "", ".":
			continue
		case "..":
			dir = filepath.Dir(dir)
			continue
		}
		next := filepath.Join(dir, part)
		if !more && !followFinal {
			return next, nil
		}
		info, err := os.Lstat(next)
		if errors.Is(err, os.ErrNotExist) || err == nil && info.Mode()&os.ModeSymlink == 0 {
			dir = next
			continue
		}
		if err != nil {
			return "", err
		}
		hops++
		if hops > limits.MaxSymlinkHops {
			return "", fmt.Errorf("too many symlinks resolving %q", path)
		}
		target, err := os.Readlink(next)
		if err != nil {
			return "", err
		}
		if filepath.IsAbs(target) {
			dir = "/"
		}
		p = target
		if more {
			p += "/" + rest
		}
	}
	return dir, nil
}

// Within compares normalized absolute paths at a directory boundary.
func Within(root, path string) bool {
	return filepath.IsAbs(root) && filepath.IsAbs(path) && (root == path || root == "/" || strings.HasPrefix(path, root+"/"))
}

// GitCommonDir resolves a checkout's .git directory or gitfile and its
// optional commondir. Each relative pointer is based at its containing dir.
func GitCommonDir(root string) (string, error) {
	dir, err := Resolve(root, ".git", true)
	if err != nil {
		return "", err
	}
	info, err := os.Stat(dir)
	if err != nil {
		return "", err
	}
	if !info.IsDir() {
		dir, err = pointer(dir, "gitdir: ")
		if err != nil {
			return "", err
		}
	}
	common := filepath.Join(dir, "commondir")
	if _, err := os.Lstat(common); errors.Is(err, os.ErrNotExist) {
		return dir, nil
	}
	return pointer(common, "")
}

func pointer(path, prefix string) (string, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", fmt.Errorf("invalid git pointer %q", path)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	target, ok := strings.CutPrefix(strings.TrimRight(string(data), "\r\n"), prefix)
	if !ok || target == "" || strings.ContainsAny(target, "\r\n") {
		return "", fmt.Errorf("invalid git pointer %q", path)
	}
	dir, err := Resolve(filepath.Dir(path), target, true)
	if err != nil {
		return "", err
	}
	info, err = os.Stat(dir)
	if err != nil {
		return "", err
	}
	if !info.IsDir() {
		return "", fmt.Errorf("git pointer %q does not name a directory", path)
	}
	return dir, nil
}

// Canonical mirrors guard_canon_path and guard_canon_path_nofollow. Bash
// uses logical cd on the longest existing directory prefix, then pwd -P,
// then collapses a possibly missing tail. Resolve separately gives the
// physical target when '..' follows a directory symlink.
func Canonical(cwd, path string, followFinal bool) (string, error) {
	// Like the guard's drive-root fixture, never prefix a drive path with cwd.
	if len(path) >= 3 && path[1] == ':' && (path[2] == '/' || path[2] == '\\') && (path[0] >= 'A' && path[0] <= 'Z' || path[0] >= 'a' && path[0] <= 'z') {
		return path[:2] + filepath.Clean("/"+path[3:]), nil
	}
	p, err := absolute(cwd, path)
	if err != nil {
		return "", err
	}
	prefix, tail := p, ""
	if !followFinal && !strings.HasSuffix(p, "/") {
		if info, err := os.Lstat(p); err == nil && info.Mode()&os.ModeSymlink != 0 {
			prefix, tail = filepath.Split(p)
		}
	}
	for {
		info, err := os.Stat(prefix)
		if err == nil && info.IsDir() {
			break
		}
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
		parent, name := filepath.Split(strings.TrimRight(prefix, "/"))
		if parent == "" {
			return "", os.ErrInvalid
		}
		prefix, tail = parent, name+"/"+tail
	}
	head, err := filepath.EvalSymlinks(filepath.Clean(prefix))
	if err != nil {
		return "", err
	}
	full := filepath.Join(head, tail)
	if followFinal {
		info, err := os.Lstat(full)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
		if err == nil && info.Mode()&os.ModeSymlink != 0 {
			return Resolve("/", full, true)
		}
	}
	return full, nil
}
