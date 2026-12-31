package telemetry

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"
)

// The TEL-3 columns of one failed Bash call. A nil field is stored as NULL.
type failure struct {
	Class, Program, Excerpt *string
	Exit                    *int
}

const redacted = "[REDACTED]"

var (
	exitLine    = regexp.MustCompile(`^Exit code (-?\d+)$`)
	programName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._+-]{0,39}$`)
	// The scrub is a superset of ledger-append.sh's scrub_secrets.
	scrubTokens = regexp.MustCompile(`[0-9]{8,10}\s*:\s*[A-Za-z0-9_-]{35}|sk-[A-Za-z0-9][A-Za-z0-9_-]{15,}|AKIA[0-9A-Z]{16}|ghs_[A-Za-z0-9_.-]{100,}|(?:gh[pousr]_|github_pat_|glpat-|xox[abpr]-)[A-Za-z0-9_-]*`)
	scrubBearer = regexp.MustCompile(`(?i)\b(bearer)\s+[A-Za-z0-9._-]{16,}`)
	scrubURL    = regexp.MustCompile(`(://)[^\s/]+@`)
	assignment  = regexp.MustCompile(`(?i)([A-Za-z0-9_-]*(?:token|secret|key|password|passwd|auth|credential)[A-Za-z0-9_-]*["']?\s*[=:]\s*)((?:(?:bearer|basic|token)\s+)?(?:"[^"]*"|'[^']*'|[^\s"']+))`)
	longRun     = regexp.MustCompile(`[A-Za-z0-9_+/=-]{32,}`)
	hexOnly     = regexp.MustCompile(`^[0-9a-fA-F]+$`)
)

func scrub(text string) string {
	text = scrubTokens.ReplaceAllString(text, redacted)
	text = scrubBearer.ReplaceAllString(text, "$1 "+redacted)
	text = scrubURL.ReplaceAllString(text, "${1}"+redacted+"@")
	text = assignment.ReplaceAllString(text, "${1}"+redacted)
	return longRun.ReplaceAllStringFunc(text, func(run string) string {
		if hexOnly.MatchString(run) {
			return run
		}
		return redacted
	})
}

// classify reads a Claude Code PostToolUseFailure of Bash. It runs no process
// and never changes the verdict; a panic leaves the class "other" alone.
func classify(e Event) (f failure) {
	if e.Harness != "claude" || e.Name != "PostToolUseFailure" || e.Tool != "Bash" {
		return failure{}
	}
	other := "other"
	defer func() {
		if recover() != nil {
			f = failure{Class: &other}
		}
	}()
	first, body, _ := strings.Cut(e.Error, "\n")
	if m := exitLine.FindStringSubmatch(first); m == nil {
		body = e.Error
	} else if n, err := strconv.Atoi(m[1]); err == nil {
		f.Exit = &n
	}
	class := failureClass(e.Interrupted, f.Exit, first, body)
	f.Class = &class
	f.Program = program(e.Command)
	f.Excerpt = excerpt(body)
	return f
}

func failureClass(interrupted bool, exit *int, first, body string) string {
	code := -1
	if exit != nil {
		code = *exit
	}
	has := func(parts ...string) bool {
		for _, p := range parts {
			if strings.Contains(body, p) {
				return true
			}
		}
		return false
	}
	switch {
	case interrupted:
		return "interrupted"
	// Claude Code 2.1.353 writes its timeout line under "Exit code 143".
	case code == 124 || strings.Contains(first, "timed out") || strings.HasPrefix(body, "Command timed out"):
		return "timeout"
	case code == 137 || code == 143 || strings.HasPrefix(body, "Killed"):
		return "killed"
	case code == 127 || has("command not found"):
		return "not-found"
	case code == 126 || has("Permission denied"):
		return "permission"
	case has("No such file or directory"):
		return "no-such-file"
	case has("syntax error", "unexpected token"):
		return "syntax"
	case code == 2 && has("usage:", "unknown option", "unrecognized"):
		return "usage"
	case has("Could not resolve host", "Connection refused", "Connection timed out"):
		return "network"
	case strings.HasPrefix(body, "fatal:") || has("\nfatal:"):
		return "git"
	case code == 1 && strings.TrimSpace(body) == "":
		return "no-match"
	}
	return "other"
}

// Only a first word that names an executable is stored.
func program(command string) *string {
	word := strings.TrimLeft(command, " \t\r\n")
	if i := strings.IndexAny(word, " \t\r\n"); i >= 0 {
		word = word[:i]
	}
	if word == "" || strings.ContainsAny(word, "=\"'$`\\") {
		return nil
	}
	switch {
	case filepath.IsAbs(word):
		st, err := os.Stat(word)
		if err != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0o111 == 0 {
			return nil
		}
	case strings.Contains(word, "/"):
		return nil
	default:
		if _, err := exec.LookPath(word); err != nil {
			return nil
		}
	}
	name := filepath.Base(word)
	if !programName.MatchString(name) || scrub(name) != name {
		return nil
	}
	return &name
}

// Scrub the whole body before the cut, so a secret across it stays redacted.
func excerpt(body string) *string {
	if !utf8.ValidString(body) || strings.ContainsRune(body, utf8.RuneError) {
		return nil
	}
	clean := scrub(body)
	for _, m := range assignment.FindAllStringSubmatch(clean, -1) {
		if m[2] != redacted {
			return nil
		}
	}
	if points := []rune(clean); len(points) > 200 {
		clean = string(points[:200])
	}
	if clean == "" {
		return nil
	}
	return &clean
}
