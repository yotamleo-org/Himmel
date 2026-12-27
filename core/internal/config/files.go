package config

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"himmel/core/internal/safefs"
)

const gitBudget = 5 * time.Second

// A missing file returns (nil, nil). Both parent and leaf must be link-free.
func readPolicyFile(dir, name string) ([]byte, error) {
	raw, err := safefs.ReadFile(dir, name)
	if safefs.Missing(err) {
		return nil, nil
	}
	return raw, err
}

func isRecord(v any) bool {
	_, ok := v.(map[string]any)
	return ok
}

func operatorConfig(path string) (map[string]any, error) {
	raw, err := readPolicyFile(filepath.Dir(path), filepath.Base(path))
	if err != nil || raw == nil {
		return map[string]any{}, err
	}
	var doc any
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, err
	}
	m, ok := doc.(map[string]any)
	if !ok {
		return nil, errors.New("invalid policy")
	}
	for _, v := range []any{m["policy"], member(m["policy"], "guards"), member(m["policy"], "workflowGuards")} {
		if v != nil && !isRecord(v) {
			return nil, errors.New("invalid policy")
		}
	}
	return m, nil
}

// Any link, unreadable file or value other than true switches nothing on.
func optIns(dir string) map[string]bool {
	if dir == "" {
		return nil
	}
	raw, err := safefs.ReadFile(dir, "config.json")
	if err != nil {
		return nil
	}
	var doc any
	if json.Unmarshal(raw, &doc) != nil {
		return nil
	}
	on := map[string]bool{}
	switches, _ := member(member(doc, "policy"), "workflowGuards").(map[string]any)
	for key, value := range switches {
		on[key] = value == true
	}
	return on
}

func gitTimeout(deadline time.Time) time.Duration {
	if deadline.IsZero() {
		return gitBudget
	}
	return min(gitBudget, time.Until(deadline))
}

// GitCommonDir is dir's absolute git common directory, "" outside a
// repository. The call is bounded by deadline, or gitBudget when it is zero.
func GitCommonDir(dir string, deadline time.Time) (string, error) {
	budget := gitTimeout(deadline)
	if budget <= 0 {
		return "", errors.New("the entry deadline passed before git could run")
	}
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", "rev-parse", "--path-format=absolute", "--git-common-dir")
	cmd.Dir = dir
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "LC_ALL=C", "GIT_TERMINAL_PROMPT=0"}
	cmd.WaitDelay = 100 * time.Millisecond
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		if ctx.Err() == nil && strings.Contains(stderr.String(), "not a git repository") {
			return "", nil
		}
		return "", errors.New("cannot resolve primary checkout")
	}
	return strings.TrimRight(stdout.String(), " \t\r\n"), nil
}

// Only a tracked overlay can request automatic wiring. Local edits may
// still raise modes for an already active project.
func OverlayActivates(dir string, deadline time.Time) (bool, error) {
	common, err := GitCommonDir(dir, deadline)
	if err != nil || common == "" {
		return false, err
	}
	primary := filepath.Dir(common)
	raw, err := readPolicyFile(filepath.Join(primary, ".himmel"), "project.conf")
	if err != nil {
		return false, err
	}
	if value, _ := ProjectValue(string(raw), "activated"); value != "true" {
		return false, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), gitTimeout(deadline))
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", "ls-files", "-z", "--", ".himmel/project.conf")
	cmd.Dir = primary
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "LC_ALL=C", "GIT_TERMINAL_PROMPT=0"}
	cmd.WaitDelay = 100 * time.Millisecond
	out, err := cmd.Output()
	return string(out) == ".himmel/project.conf\x00", err
}

func projectConf(dir string, deadline time.Time) (string, error) {
	common, err := GitCommonDir(dir, deadline)
	if err != nil || common == "" {
		return "", err
	}
	raw, err := readPolicyFile(filepath.Join(filepath.Dir(common), ".himmel"), "project.conf")
	return string(raw), err
}

func jsSpace(r rune) bool {
	return strings.ContainsRune("\t\n\v\f\r \u00a0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff", r) || (r >= 0x2000 && r <= 0x200a)
}

var (
	trailingComment = regexp.MustCompile(`[\t\n\v\f\r \x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]+#[^\n\r\x{2028}\x{2029}]*$`)
	quoted          = regexp.MustCompile(`^(?:"([^\n\r\x{2028}\x{2029}]*)"|'([^\n\r\x{2028}\x{2029}]*)')$`)
)

// The first assignment wins, after stripping a trailing comment and one pair of quotes.
func ProjectValue(text, key string) (string, bool) {
	return projectValue(text, key)
}

func projectValue(text, key string) (string, bool) {
	for line := range strings.SplitSeq(text, "\n") {
		i := strings.IndexByte(line, '=')
		if i < 0 || strings.TrimFunc(line[:i], jsSpace) != key {
			continue
		}
		v := strings.TrimFunc(trailingComment.ReplaceAllString(line[i+1:], ""), jsSpace)
		if m := quoted.FindStringSubmatch(v); m != nil {
			return m[1] + m[2], true
		}
		return v, true
	}
	return "", false
}
