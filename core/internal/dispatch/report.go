package dispatch

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"

	"himmel/core/internal/integrity"
)

const (
	watchdogRel        = "scripts/hooks/auto-arm-on-cap.sh"
	contextGuardRel    = "scripts/hooks/guard-worker-context-handoff.sh"
	reportTranscriptB  = 1 << 20
	reportTranscriptLn = 400
	driftFallback      = "its content differs from the session pin"
)

var (
	reportProjectDir = regexp.MustCompile(`^/[A-Za-z0-9._+/-]+$`)
	reportAppend     = regexp.MustCompile("^[ \\t\\n]*bash[ \\t]+([A-Za-z0-9._+/-]+)[ \\t]+(?:([A-Za-z0-9._+/-]+)|'([^'\\n]*)')[ \\t]+(?:'BLOCKED — [^'\\n]*'|\"BLOCKED — [^\"$`\\\\\\n]*\")[ \\t\\n]*$")
	reportSuccession = regexp.MustCompile("^- (?:[0-9][0-9]:[0-9][0-9] )?(?:LIVE — )?SUCCESSION accepted: (`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+) replaces (`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+)[ \\t\\r]*$")
	reportDocPath    = regexp.MustCompile("/[^\\t\\n\\v\\f\\r \\x{a0}\\x{1680}\\x{2000}-\\x{200a}\\x{2028}\\x{2029}\\x{202f}\\x{205f}\\x{3000}\\x{feff}\"'`]+\\.md")
	reportLoadDoc    = regexp.MustCompile(`^load (/.*\.md) and continue`)
	resultsHeading   = regexp.MustCompile(`^## Results([\t\n\v\f\r \x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]|$)`)
)

func reason(v integrity.Verdict) string {
	if v.Reason == "" {
		return driftFallback
	}
	return v.Reason
}

func readableFile(p string) bool {
	st, err := os.Stat(p)
	return err == nil && st.Mode().IsRegular() && syscall.Access(p, 4) == nil
}

func firstUserText(transcript string) string {
	if transcript == "" || !readableFile(transcript) {
		return ""
	}
	f, err := os.Open(transcript) //nolint:gosec // G304: the harness's own transcript path, read for the report pass only.
	if err != nil {
		return ""
	}
	defer func() { _ = f.Close() }()
	buf, err := io.ReadAll(io.LimitReader(f, reportTranscriptB))
	if err != nil {
		return ""
	}
	sc := bufio.NewScanner(strings.NewReader(string(buf)))
	sc.Buffer(make([]byte, 0, 64<<10), reportTranscriptB)
	for n := 0; sc.Scan() && n < reportTranscriptLn; n++ {
		line := sc.Text()
		if strings.TrimSpace(line) == "" {
			continue
		}
		var entry struct {
			Type    string `json:"type"`
			IsMeta  bool   `json:"isMeta"`
			Message *struct {
				Content any `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal([]byte(line), &entry) != nil {
			return ""
		}
		if entry.Type != "user" || entry.IsMeta {
			continue
		}
		if entry.Message == nil {
			return ""
		}
		switch c := entry.Message.Content.(type) {
		case string:
			return c
		case []any:
			parts := make([]string, 0, len(c))
			for _, p := range c {
				text, _ := asMap(p)["text"].(string)
				parts = append(parts, text)
			}
			return strings.Join(parts, " ")
		}
		return ""
	}
	return ""
}

func asMap(v any) map[string]any {
	m, _ := v.(map[string]any)
	return m
}

type reportCtx struct {
	doc   string
	chief string
}

func (r *run) reportContext() reportCtx {
	ctx := reportCtx{chief: envValue(r.opts.Env, "HIMMEL_CONSOLE_NAME")}
	transcript, _ := r.call.Input["transcript_path"].(string)
	text := firstUserText(transcript)
	doc := reportDocPath.FindString(text)
	if doc == "" || !readableFile(doc) {
		if m := reportLoadDoc.FindStringSubmatch(text); m != nil {
			doc = m[1]
		}
	}
	if doc == "" || !readableFile(doc) {
		return ctx
	}
	ctx.doc = doc
	body, err := os.ReadFile(doc) //nolint:gosec // G304: the handover doc the session was started on.
	if err != nil {
		return ctx
	}
	accepted := map[string]bool{ctx.chief: true}
	results := false
	for line := range strings.SplitSeq(string(body), "\n") {
		if resultsHeading.MatchString(line) {
			results = true
			continue
		}
		if !results {
			continue
		}
		if m := reportSuccession.FindStringSubmatch(line); len(m) == 3 && accepted[strings.ReplaceAll(m[2], "`", "")] {
			ctx.chief = strings.ReplaceAll(m[1], "`", "")
			accepted[ctx.chief] = true
		}
	}
	return ctx
}

func (r *run) reportAppendScript() string {
	dir := strings.TrimRight(strings.ReplaceAll(r.opts.Project, `\`, "/"), "/")
	if !reportProjectDir.MatchString(dir) {
		return ""
	}
	return dir + "/scripts/handover/chief-kit/append-results.sh"
}

func (r *run) reportCallKind(ctx reportCtx) string {
	input := asMap(r.call.Input["tool_input"])
	switch r.call.Tool {
	case "ListAgents":
		return "ListAgents"
	case "ToolSearch":
		q, ok := input["query"].(string)
		if !ok {
			return ""
		}
		names, found := strings.CutPrefix(strings.TrimSpace(q), "select:")
		if !found {
			return ""
		}
		for n := range strings.SplitSeq(names, ",") {
			if strings.TrimSpace(n) == "SendMessage" {
				return "ToolSearch"
			}
		}
	case "SendMessage":
		to, _ := input["to"].(string)
		if to != "" && (to == envValue(r.opts.Env, "HIMMEL_CONSOLE_NAME") || to == ctx.chief) {
			return "SendMessage"
		}
	case "Bash":
		m := reportAppend.FindStringSubmatch(r.call.Command)
		script := r.reportAppendScript()
		if m != nil && script != "" && m[1] == script && ctx.doc != "" && m[2]+m[3] == ctx.doc {
			return "append-results"
		}
	}
	return ""
}

func (r *run) reportDenyLine(ctx reportCtx) string {
	script := r.reportAppendScript()
	appendLine := "bash " + script + " '" + ctx.doc + "' 'BLOCKED — <why, with no single quote>'"
	switch {
	case script == "":
		appendLine = "no append report: CLAUDE_PROJECT_DIR holds a character outside A-Za-z0-9._+/-"
	case ctx.doc == "" || strings.Contains(ctx.doc, "'"):
		appendLine = "no append report: no usable handover doc was found for this session"
	}
	return "himmel: this session can still report while it is refused: ToolSearch select:SendMessage; ListAgents; SendMessage to " +
		ctx.chief + "; " + appendLine + ". Every other call stays refused: ask your chief to relaunch you through the bypass queue (docs/internals/bypass-launch-route.md)."
}

// integrityException returns a notice when a failed member may be skipped,
// and otherwise a line to add to the deny ("" when there is none).
func (r *run) integrityException(script string, v integrity.Verdict) (skip bool, text string) {
	if !integrity.IsPinDrift(v.Reason) || filepath.Join(r.opts.Project, v.RelPath) != script || (v.Reason != "" && v.Reason != "not the anchor tip") {
		return false, ""
	}
	if r.checker.IsProjectMember(script, watchdogRel) {
		return true, "himmel: auto-arm-on-cap.sh was NOT run (" + v.RelPath + ": " + reason(v) + "). It is a fail-open watchdog, so the tool call goes ahead. If its pin drifted, the usage-cap auto-arm stays off for the rest of this session: start a new session to restore it."
	}
	if r.event != "PreToolUse" || !r.checker.IsProjectMember(script, contextGuardRel) ||
		envValue(r.opts.Env, "HIMMEL_CONSOLE_LEG") != "1" || envValue(r.opts.Env, "HIMMEL_CONSOLE_NAME") == "" {
		return false, ""
	}
	ctx := r.reportContext()
	if kind := r.reportCallKind(ctx); kind != "" {
		return true, "himmel: guard-worker-context-handoff.sh was NOT run on this " + kind + " report call (" + v.RelPath + ": " + reason(v) + "); every other call stays refused."
	}
	return false, r.reportDenyLine(ctx)
}

// takeOnce reports whether this is the first call to claim name for the
// session, through an exclusive marker beside the record.
func takeOnce(dir, session, name string) bool {
	f, err := os.OpenFile(filepath.Join(dir, session+"."+name), os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600) //nolint:gosec // G304: exclusive marker in the session directory with a validated session ID.
	if err != nil {
		return false
	}
	_ = f.Close()
	return true
}
