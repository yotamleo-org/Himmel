package readsecrets

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

const maxPiece = 200

// marks holds a part of every name the script takes for a secret's.
var marks = []string{
	"env", "id_rsa", "id_ed25519", "credential", "secret", ".pem", ".key", ".p12", ".pfx", "adc.json",
	"application_default", "access_tokens", "netrc", "npmrc", "pgpass", "pypirc", "tfstate", ".ssh", ".aws", ".kube",
	".gnupg", "config", "hosts.yml", "oauth", "token", "auth.json", "gcloud", "api-credit", "userdata", ".codex",
	".gemini", "peer-bridge", "cr-floor",
}

// places are the folders the script looks for where a path really lies.
var places = []string{
	"/.himmel/secrets", "/.himmel/peer-bridge", "/.himmel/cr-floor-key", "/.config/himmel/peer-bridge", "config-audit",
	"/.codex/auth.json", "/.gemini/", "userdata/providers/", "/.config/gcloud", "legacy_credentials", "api-credit",
	"/.ssh/",
}

// folders are the places in which the script judges a command once more when it
// changes into one of them.
var folders = []string{
	"/.ssh/", "/.aws/", "/.kube/", "/.docker/", "/gh/", "/gcloud/", "/legacy_credentials/", "/config-audit/",
	"/.himmel/", "/userdata/", "/proc/", "/peer-bridge/",
}

const maxFolders = 32

func names(lower string) bool {
	return slices.ContainsFunc(marks, func(m string) bool { return strings.Contains(lower, m) })
}

type proof struct {
	dir, home string
	tokens    []string
	in        guards.Input
	script    string
	proven    map[string]bool
}

func (p proof) from(dir string) proof {
	p.dir = dir
	return p
}

// path says that the script takes this file name for no secret's.
func (p proof) path(s string) bool {
	for i := range len(s) {
		if s[i] < 0x20 || s[i] > 0x7e {
			return false
		}
	}
	s = unquote.Replace(s)
	return !names(strings.ToLower(s)) && p.plain(s)
}

// candidates asks path about a word and about each tail of it that the script
// reads as a file name of its own.
func (p proof) candidates(s string) bool {
	if len(s) > maxPiece {
		return false
	}
	option := strings.HasPrefix(s, "-")
	for i := range len(s) {
		if i > 0 && !option && strings.IndexByte("=:@! ", s[i-1]) < 0 {
			continue
		}
		if !p.plain(s[i:]) {
			return false
		}
	}
	return true
}

func (p proof) plain(s string) bool {
	if s == "" {
		return true
	}
	if p.token("/" + strings.TrimLeft(s, "/")) {
		return false
	}
	if rest, ok := strings.CutPrefix(s, "~/"); ok {
		s = p.home + "/" + rest
	}
	if !strings.HasPrefix(s, "/") {
		s = p.dir + "/" + s
	}
	if _, err := os.Lstat(s); err != nil {
		return true
	}
	real, err := filepath.EvalSymlinks(s)
	if err != nil {
		return false
	}
	lower := strings.ToLower(real)
	if real != filepath.Clean(s) && names(lower) {
		return false
	}
	return !slices.ContainsFunc(places, func(m string) bool { return strings.Contains(lower+"/", m) }) && !p.token(real)
}

// visits gives every folder the command can stand in. It gives up on a folder
// the script judges on its own and on a target that is not written out.
func (p proof) visits(segments [][]string) ([]string, bool) {
	at := []string{p.dir}
	for _, words := range segments {
		to, ok := cdTarget(words)
		if !ok {
			continue
		}
		if to == "-" || strings.ContainsAny(to, "$*?[{") {
			return nil, false
		}
		if to == "~" || strings.HasPrefix(to, "~/") {
			to = p.home + to[1:]
		}
		if strings.HasPrefix(to, "~") {
			return nil, false
		}
		bases := slices.Clone(at)
		if strings.HasPrefix(to, "/") {
			bases = []string{""}
		}
		for _, b := range bases {
			for _, f := range []string{filepath.Clean(b + "/" + to), b + "/" + to} {
				info, err := os.Stat(f)
				if errors.Is(err, fs.ErrNotExist) || err == nil && !info.IsDir() {
					continue
				}
				if err != nil {
					return nil, false
				}
				real, err := filepath.EvalSymlinks(f)
				if err != nil || p.guarded(strings.ToLower(real)) {
					return nil, false
				}
				for _, v := range []string{filepath.Clean(f), real} {
					if !slices.Contains(at, v) {
						at = append(at, v)
					}
				}
				if len(at) > maxFolders {
					return nil, false
				}
			}
		}
	}
	return at, true
}

func cdTarget(words []string) (string, bool) {
	i := slices.Index(words, "cd")
	if i < 0 {
		return "", false
	}
	rest := words[i+1:]
	for j, w := range rest {
		if w == "--" && j+1 < len(rest) {
			return rest[j+1], true
		}
		if w == "-" || !strings.HasPrefix(w, "-") {
			return w, true
		}
	}
	return "~", true
}

func (p proof) guarded(lower string) bool {
	return slices.ContainsFunc(folders, func(m string) bool { return strings.Contains(lower+"/", m) }) ||
		slices.ContainsFunc(p.tokens, func(g string) bool {
			d := filepath.Dir(g)
			return shell.Glob(d, lower) || shell.Glob(d+"/*", lower)
		})
}

// login says that a search over the folder s may read a login token in it.
func (p proof) login(s string) bool {
	if s == "~" || strings.HasPrefix(s, "~/") {
		s = p.home + s[1:]
	}
	if !strings.HasPrefix(s, "/") {
		s = p.dir + "/" + s
	}
	real, err := filepath.EvalSymlinks(s)
	if err != nil {
		return !errors.Is(err, fs.ErrNotExist)
	}
	lower := strings.ToLower(real)
	return strings.Contains(lower+"/", "/userdata/providers/") ||
		slices.ContainsFunc(p.tokens, func(g string) bool { return shell.Glob(filepath.Dir(g), lower) })
}

func (p proof) token(path string) bool {
	lower := strings.ToLower(path)
	return slices.ContainsFunc(p.tokens, func(g string) bool { return shell.Glob(g, lower) })
}
