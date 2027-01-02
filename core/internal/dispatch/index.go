package dispatch

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"path"
	"regexp"
	"regexp/syntax"
	"slices"
	"strings"
	"time"

	"himmel/core/internal/config"
)

var IndexFormats = []int{1}

type IndexMember struct {
	Script    string `json:"script"`
	Guard     string `json:"guard"`
	Trigger   string `json:"trigger,omitempty"`
	Order     *int   `json:"order,omitempty"`
	Module    string `json:"module,omitempty"`
	TimeoutS  int    `json:"timeout_s,omitempty"`
	TimeoutMS int    `json:"timeout_ms,omitempty"`
	// LookForApproval asks for a look for a waiting approval before any check
	// of the entry, and once more before this one.
	LookForApproval bool `json:"look_for_approval,omitempty"`
	// When limits the row, in an entry, to the calls it names; the look for an
	// approval is made all the same.
	When *When `json:"when,omitempty"`
	// GoOnly never starts the check's bash file: a call the Go check gives no
	// answer for ends the program with ErrHandedBack.
	GoOnly bool `json:"go_only,omitempty"`
}

// ErrHandedBack says that a check with GoOnly left the call to its bash file.
var ErrHandedBack = errors.New("left to its bash file")

func (m IndexMember) window() time.Duration {
	if m.TimeoutMS > 0 {
		return time.Duration(m.TimeoutMS) * time.Millisecond
	}
	return time.Duration(m.TimeoutS) * time.Second
}

type Group struct {
	ID        string        `json:"id"`
	Event     string        `json:"event"`
	Matcher   string        `json:"matcher,omitempty"`
	Harnesses []string      `json:"harnesses,omitempty"`
	BudgetMS  int           `json:"budget_ms,omitempty"`
	Members   []IndexMember `json:"members"`

	matcher *regexp.Regexp
}

type Index struct {
	Format *int    `json:"format"`
	Groups []Group `json:"groups"`
}

const maxTimeoutS = 600

func compileMatcher(m string) (*regexp.Regexp, error) {
	if m == "" || m == "*" {
		return nil, nil
	}
	return regexp.Compile(`^(?:` + m + `)$`)
}

func safeRel(p string) bool {
	return p != "" && !path.IsAbs(p) && path.Clean(p) == p && p != ".." && !strings.HasPrefix(p, "../") && !strings.Contains(p, `\`)
}

func DecodeIndex(raw []byte) (*Index, error) {
	var idx Index
	if err := config.StrictDecode(raw, &idx); err != nil {
		return nil, err
	}
	if idx.Format == nil || !slices.Contains(IndexFormats, *idx.Format) {
		return nil, errors.New("unknown or missing format version")
	}
	if len(idx.Groups) == 0 {
		return nil, errors.New("the index has no groups")
	}
	ids := map[string]bool{}
	for gi := range idx.Groups {
		g := &idx.Groups[gi]
		if g.ID == "" || g.Event == "" || ids[g.ID] {
			return nil, fmt.Errorf("group %d has no id, no event or a duplicate id", gi)
		}
		ids[g.ID] = true
		if len(g.Members) == 0 {
			return nil, fmt.Errorf("group %s has no members", g.ID)
		}
		if g.BudgetMS < 0 || g.BudgetMS > 600000 {
			return nil, fmt.Errorf("group %s has an invalid budget", g.ID)
		}
		var err error
		if g.matcher, err = compileMatcher(g.Matcher); err != nil {
			return nil, fmt.Errorf("group %s: %w", g.ID, err)
		}
		last := -1
		for mi := range g.Members {
			m := &g.Members[mi]
			switch {
			case !safeRel(m.Script):
				return nil, fmt.Errorf("group %s member %d: script %q is not a clean project-relative path", g.ID, mi, m.Script)
			case m.Guard == "":
				return nil, fmt.Errorf("group %s member %s names no guard", g.ID, m.Script)
			case m.TimeoutS < 0 || m.TimeoutS > maxTimeoutS:
				return nil, fmt.Errorf("group %s member %s: timeout_s out of range", g.ID, m.Script)
			case m.TimeoutMS < 0 || m.TimeoutMS > maxTimeoutS*1000:
				return nil, fmt.Errorf("group %s member %s: timeout_ms out of range", g.ID, m.Script)
			case (g.Members[0].Order == nil) != (m.Order == nil):
				return nil, fmt.Errorf("group %s mixes explicit and implicit order", g.ID)
			case m.Order != nil && *m.Order <= last:
				return nil, fmt.Errorf("group %s member %s: order is not strictly increasing", g.ID, m.Script)
			}
			if m.When != nil {
				if err := m.When.valid(); err != nil {
					return nil, fmt.Errorf("group %s member %s: %w", g.ID, m.Script, err)
				}
			}
			if m.Order != nil {
				last = *m.Order
			}
		}
	}
	return &idx, nil
}

func (idx *Index) Select(event, harness, rawTool string) []Group {
	var out []Group
	for _, g := range idx.Groups {
		if g.Event != event || (len(g.Harnesses) > 0 && !slices.Contains(g.Harnesses, harness)) {
			continue
		}
		if (toolEvents[event] || event == "SessionStart") && g.matcher != nil && !g.matcher.MatchString(rawTool) {
			continue
		}
		out = append(out, g)
	}
	return out
}

// An absent or invalid trigger keeps the member runnable.
func (m IndexMember) triggered(c Call) bool {
	if m.Trigger == "" {
		return true
	}
	if c.Command != "" {
		return triggerMatches(m.Trigger, c.Command)
	}
	ti, ok := c.Input["tool_input"]
	if !ok {
		return triggerMatches(m.Trigger, "")
	}
	var encoded bytes.Buffer
	enc := json.NewEncoder(&encoded)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(ti); err != nil {
		return true
	}
	texts := appendStrings([]string{strings.TrimSuffix(encoded.String(), "\n")}, ti)
	return slices.ContainsFunc(texts, func(text string) bool { return triggerMatches(m.Trigger, text) })
}

func appendStrings(texts []string, value any) []string {
	switch v := value.(type) {
	case string:
		return append(texts, v)
	case map[string]any:
		for _, item := range v {
			texts = appendStrings(texts, item)
		}
	case []any:
		for _, item := range v {
			texts = appendStrings(texts, item)
		}
	}
	return texts
}

func triggerMatches(trigger, subject string) bool {
	if regexp.QuoteMeta(trigger) == trigger {
		return strings.Contains(subject, trigger)
	}
	parsed, err := syntax.Parse(trigger, syntax.POSIX)
	if err != nil {
		return true
	}
	if !hasAnchors(parsed, subject) {
		return false
	}
	re, err := regexp.CompilePOSIX(trigger)
	return err != nil || re.MatchString(subject)
}

// Only required literals may rule out a match. Optional repetitions and
// character classes impose no literal requirement.
func hasAnchors(re *syntax.Regexp, subject string) bool {
	switch re.Op {
	case syntax.OpLiteral:
		return re.Flags&syntax.FoldCase != 0 || strings.Contains(subject, string(re.Rune))
	case syntax.OpAlternate:
		return slices.ContainsFunc(re.Sub, func(sub *syntax.Regexp) bool { return hasAnchors(sub, subject) })
	case syntax.OpConcat, syntax.OpCapture, syntax.OpPlus, syntax.OpRepeat:
		if re.Op == syntax.OpRepeat && re.Min == 0 {
			return true
		}
		for _, sub := range re.Sub {
			if !hasAnchors(sub, subject) {
				return false
			}
		}
	}
	return true
}
