package readsecrets

import (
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

func (p proof) token(path string) bool {
	lower := strings.ToLower(path)
	return slices.ContainsFunc(p.tokens, func(g string) bool { return shell.Glob(g, lower) })
}
