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
	".gemini", "peer-bridge", "cr-floor", "etc/shadow", "etc/gshadow",
}

// places are the folders the script looks for where a path really lies.
var places = []string{
	"/.himmel/secrets", "/.himmel/peer-bridge", "/.himmel/cr-floor-key", "/.config/himmel/peer-bridge", "config-audit",
	"/.codex/auth.json", "/.gemini/", "userdata/providers/", "/.config/gcloud", "legacy_credentials", "api-credit",
	"/.ssh/", "/etc/shadow", "/etc/gshadow",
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
	if err != nil || p.secretOnTheWay(s) {
		return false
	}
	lower := strings.ToLower(real)
	if real != filepath.Clean(s) && names(lower) {
		return false
	}
	return !slices.ContainsFunc(places, func(m string) bool { return strings.Contains(lower+"/", m) }) && !p.token(real)
}

const maxHops = 40

func (p proof) secretOnTheWay(s string) bool {
	at := strings.TrimRight(s, "/")
	for range maxHops + 1 {
		to, err := os.Readlink(at)
		if err != nil {
			return false
		}
		if !strings.HasPrefix(to, "/") {
			to = at[:strings.LastIndex(at, "/")+1] + to
		}
		lower := strings.ToLower(filepath.Clean(to))
		if names(lower) || p.token(lower) {
			return true
		}
		at = to
	}
	return true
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

const maxLinks = 50

// login says that a search over the folder s may read a login token in it or
// further down.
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
	key := "no login below " + real
	if p.proven[key] {
		return false
	}
	if p.below(real) {
		return true
	}
	entries, err := os.ReadDir(real)
	if err != nil {
		info, err := os.Stat(real)
		return err != nil || info.IsDir()
	}
	links := 0
	for _, e := range entries {
		if e.Type()&fs.ModeSymlink == 0 {
			continue
		}
		if links++; links > maxLinks {
			return true
		}
		if to, err := filepath.EvalSymlinks(real + "/" + e.Name()); err == nil && p.below(to) {
			return true
		}
	}
	p.proven[key] = true
	return false
}

// below asks it of one folder by its real name. It takes each auth.json for a
// token; the script looks at the files next to it.
func (p proof) below(real string) bool {
	lower := strings.TrimSuffix(strings.ToLower(real), "/")
	home, err := filepath.EvalSymlinks(p.home)
	if err != nil || strings.ContainsAny(real+p.home, `*?[\`) {
		return true
	}
	inside := func(f string) bool { return strings.HasPrefix(strings.ToLower(f)+"/", lower+"/") }
	if inside(home) || inside(p.home) || strings.Contains(lower+"/", "/userdata/providers/") {
		return true
	}
	look := []string{
		real + "/auth.json", real + "/*/auth.json", p.home + "/.himmel/codex-profiles/*/auth.json",
		real + "/userdata/providers", p.home + "/.t3/userdata/providers",
	}
	if strings.HasSuffix(lower, "/userdata") {
		look = append(look, real+"/providers")
	}
	for _, g := range p.tokens {
		if shell.Glob(filepath.Dir(g), lower) || strings.HasPrefix(g, "/") && inside(g) {
			return true
		}
		if tail, ok := strings.CutPrefix(g, "*/"); ok {
			look = append(look, real+"/"+tail, p.home+"/"+tail)
		}
	}
	return slices.ContainsFunc(look, func(pattern string) bool {
		found, err := filepath.Glob(pattern)
		return err != nil || slices.ContainsFunc(found, func(f string) bool {
			to, err := filepath.EvalSymlinks(f)
			return err != nil || inside(f) || inside(to)
		})
	})
}

func (p proof) token(path string) bool {
	lower := strings.ToLower(path)
	return slices.ContainsFunc(p.tokens, func(g string) bool { return shell.Glob(g, lower) })
}
