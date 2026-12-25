package ticket

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"
)

// Runner runs the repo's Jira CLI once with these arguments. An error that
// wraps ErrPreSend means the process never started.
type Runner func(ctx context.Context, args ...string) (stdout, stderr string, err error)

const (
	createTimeout = 120 * time.Second
	searchTimeout = 60 * time.Second
)

// CLI runs scripts/jira/dist/index.js at the given path.
func CLI(script string) Runner {
	return func(ctx context.Context, args ...string) (string, string, error) {
		cmd := exec.CommandContext(ctx, "node", append([]string{script}, args...)...)
		cmd.WaitDelay = 5 * time.Second // a child holding the pipes must not hang the job
		var out, errOut bytes.Buffer
		cmd.Stdout, cmd.Stderr = &out, &errOut
		if err := cmd.Start(); err != nil {
			return "", "", fmt.Errorf("%w: %v", ErrPreSend, err)
		}
		err := cmd.Wait()
		return out.String(), errOut.String(), err
	}
}

//go:embed cli.json
var cliTable []byte

var (
	created = regexp.MustCompile(`(?m)^(?:jira: PARTIAL: )?Created ([A-Z][A-Z0-9]*-[1-9][0-9]*)\b`)
	listed  = regexp.MustCompile(`(?m)^([A-Z][A-Z0-9]*-[1-9][0-9]*)\t`)
	preSend = preSendPattern(cliTable)
)

// preSendPattern matches only what the CLI says before its first write:
// commander argument errors, missing credentials, and its own refusals. It
// anchors at the start of stderr, so a later line of a server's reply never
// matches. A bad embedded table panics at startup.
func preSendPattern(data []byte) *regexp.Regexp {
	var table struct {
		PreSend []string `json:"pre_send"`
	}
	if err := json.Unmarshal(data, &table); err != nil || len(table.PreSend) == 0 {
		panic("ticket: invalid cli.json")
	}
	return regexp.MustCompile(`^(?:jira: warning[^\n]*\n)*(?:` + strings.Join(table.PreSend, "|") + `)`)
}

func label(digest string) string { return "mq-guardrail-" + digest[:12] }

// search looks in every status for the digest's label. A hit counts only when
// its body carries the full digest.
func (s *Service) search(ctx context.Context, digest string) (string, error) {
	read := func(args ...string) (string, string, error) {
		ctx, cancel := context.WithTimeout(ctx, searchTimeout)
		defer cancel()
		return s.Jira(ctx, args...)
	}
	out, errOut, err := read("list", "--jql", `labels = "`+label(digest)+`" ORDER BY created ASC`, "--limit", "100")
	if err != nil {
		return "", fmt.Errorf("list: %v: %s", err, errOut)
	}
	for _, hit := range listed.FindAllStringSubmatch(out, -1) {
		body, errOut, err := read("get", hit[1])
		if err != nil {
			return "", fmt.Errorf("get %s: %v: %s", hit[1], err, errOut)
		}
		if hasDigestLine(body, digest) {
			return hit[1], nil
		}
	}
	return "", nil
}

// create makes one CLI create. Any failure it cannot prove was pre-send is
// uncertain.
func (s *Service) create(ctx context.Context, p Preview) (string, error) {
	f, err := os.CreateTemp("", "guardrail-ticket-*.md")
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrPreSend, err)
	}
	defer os.Remove(f.Name())
	_, err = f.WriteString(p.Body)
	if err = errors.Join(err, f.Close()); err != nil {
		return "", fmt.Errorf("%w: %v", ErrPreSend, err)
	}
	args := []string{"create", "--type", "Task", "--title", p.Title, "--desc-file", f.Name(),
		"--labels", label(p.PromptDigest) + ",standalone"}
	if p.Sector != "" {
		args = append(args, "--sector", p.Sector)
	}
	ctx, cancel := context.WithTimeout(ctx, createTimeout)
	defer cancel()
	out, errOut, err := s.Jira(ctx, args...)
	// A printed key wins over a later failure (PARTIAL, or a kill after it).
	if m := created.FindStringSubmatch(out + "\n" + errOut); m != nil {
		return m[1], nil
	}
	switch {
	case errors.Is(err, ErrPreSend):
		return "", err
	case err != nil && ctx.Err() == nil && preSend.MatchString(strings.ReplaceAll(errOut, "\r", "")):
		return "", fmt.Errorf("%w: %s", ErrPreSend, strings.TrimSpace(errOut))
	}
	return "", fmt.Errorf("create outcome unknown: %v: %s", err, strings.TrimSpace(errOut))
}
