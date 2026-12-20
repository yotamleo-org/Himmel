package probe

import (
	"bytes"
	"encoding/json"
	"strings"
	"time"
)

// State is whether an observation carries a trustworthy reading.
type State string

// Observation states. Unknown is never 0.
const (
	StateOK      State = "ok"
	StateUnknown State = "unknown"
)

// Reason says why an observation is unknown.
type Reason string

// Unknown reasons.
const (
	ReasonNone        Reason = ""
	ReasonMalformed   Reason = "malformed"
	ReasonNoLimits    Reason = "no_rate_limits"
	ReasonMissing     Reason = "missing_window"
	ReasonTimeout     Reason = "timeout"
	ReasonHTTPError   Reason = "http_error"
	ReasonTransport   Reason = "transport_error"
	ReasonUnsupported Reason = "unsupported"
)

// Meter kinds.
const (
	KindPct        = "pct"
	KindUSDBalance = "usd_balance"
)

// Window names used by the observations.
const (
	Window5h     = "5h"
	WindowWeekly = "weekly"
	WindowCredit = "credit"
)

// Observation is one window's reading, or the reason there is none.
type Observation struct {
	Provider   string `json:"provider"`
	Bank       string `json:"bank"`
	Window     string `json:"window"`
	Kind       string `json:"kind"`
	State      State  `json:"state"`
	Reason     Reason `json:"reason,omitempty"`
	UsedCP     int    `json:"used_cp"`
	RemainMic  int64  `json:"remaining_micros"`
	ResetsAt   int64  `json:"resets_at"`
	ObservedAt int64  `json:"observed_at"`
}

func unknown(p Provider, kind, window string, r Reason, now int64) Observation {
	return Observation{Provider: p.ID, Bank: p.Bank, Window: window, Kind: kind, State: StateUnknown, Reason: r, ObservedAt: now}
}

// scalar returns the text of a JSON number or string; ok is false for
// absent, null, objects and arrays.
func scalar(raw json.RawMessage) (string, bool) {
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || string(raw) == "null" {
		return "", false
	}
	if raw[0] == '"' {
		var s string
		if json.Unmarshal(raw, &s) != nil {
			return "", false
		}
		return s, true
	}
	if raw[0] == '{' || raw[0] == '[' || raw[0] == 't' || raw[0] == 'f' {
		return "", false
	}
	return string(raw), true
}

// object decodes a JSON object; ok is false for null, absent or other types.
func object(raw json.RawMessage) (map[string]json.RawMessage, bool) {
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || raw[0] != '{' {
		return nil, false
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(raw, &m) != nil {
		return nil, false
	}
	return m, true
}

// epoch accepts Unix seconds or an RFC3339 time. Absent is 0 with ok true.
func epoch(raw json.RawMessage) (int64, bool) {
	s, present := scalar(raw)
	if !present {
		t := bytes.TrimSpace(raw)
		return 0, len(t) == 0 || string(t) == "null"
	}
	if isDigits(s) && len(s) <= 12 {
		return atoi(s), true
	}
	t, err := time.Parse(time.RFC3339, s)
	if err != nil {
		return 0, false
	}
	return t.Unix(), true
}

// pctWindow reads one percentage window from an object.
func pctWindow(c *Config, p Provider, window string, raw json.RawMessage, pctKey, resetKey string, now int64) Observation {
	m, ok := object(raw)
	if !ok {
		if len(bytes.TrimSpace(raw)) == 0 || string(bytes.TrimSpace(raw)) == "null" {
			return unknown(p, KindPct, window, ReasonMissing, now)
		}
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	text, present := scalar(m[pctKey])
	if !present {
		return unknown(p, KindPct, window, ReasonMissing, now)
	}
	cp, err := ParsePercentCP(text, c.UtilMin, c.UtilMax)
	if err != nil {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	resets, ok := epoch(m[resetKey])
	if !ok {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	return Observation{Provider: p.ID, Bank: p.Bank, Window: window, Kind: KindPct, State: StateOK, UsedCP: cp, ResetsAt: resets, ObservedAt: now}
}

// spec is one provider's windows and response parser.
type spec struct {
	windows []string
	kind    string
	parse   func(c *Config, p Provider, body []byte, now int64) []Observation
}

// failAll returns one unknown observation per window the provider reports.
func (s spec) failAll(p Provider, r Reason, now int64) []Observation {
	if len(s.windows) == 0 {
		return []Observation{unknown(p, s.kind, "", r, now)}
	}
	out := make([]Observation, 0, len(s.windows))
	for _, w := range s.windows {
		out = append(out, unknown(p, s.kind, w, r, now))
	}
	return out
}

var parsers map[string]spec

func init() {
	parsers = map[string]spec{
		"claude-statusline": {windows: []string{Window5h, WindowWeekly}, kind: KindPct, parse: parseClaudeStatusline},
		"claude-usage":      {windows: []string{Window5h, WindowWeekly}, kind: KindPct, parse: parseClaudeUsage},
		"codex":             {windows: []string{Window5h, WindowWeekly}, kind: KindPct, parse: parseCodex},
		"openrouter":        {windows: []string{WindowCredit}, kind: KindUSDBalance, parse: parseOpenRouter},
		"gemini":            {kind: KindPct, parse: parseGemini},
	}
}

func twoWindows(c *Config, p Provider, m map[string]json.RawMessage, k5, kw, pctKey, resetKey string, now int64) []Observation {
	return []Observation{
		pctWindow(c, p, Window5h, m[k5], pctKey, resetKey, now),
		pctWindow(c, p, WindowWeekly, m[kw], pctKey, resetKey, now),
	}
}

// parseClaudeStatusline reads the statusline stdin: {"rate_limits": null | {...}}.
func parseClaudeStatusline(c *Config, p Provider, body []byte, now int64) []Observation {
	s := parsers[p.ID]
	top, ok := object(body)
	if !ok {
		return s.failAll(p, ReasonMalformed, now)
	}
	rl, ok := object(top["rate_limits"])
	if !ok {
		return s.failAll(p, ReasonNoLimits, now)
	}
	return twoWindows(c, p, rl, "five_hour", "seven_day", "used_percentage", "resets_at", now)
}

// parseClaudeUsage reads the usage endpoint: {"five_hour":{"utilization":..},...}.
func parseClaudeUsage(c *Config, p Provider, body []byte, now int64) []Observation {
	top, ok := object(body)
	if !ok {
		return parsers[p.ID].failAll(p, ReasonMalformed, now)
	}
	return twoWindows(c, p, top, "five_hour", "seven_day", "utilization", "resets_at", now)
}

// parseCodex reads account/rateLimits/read, bare or in a JSON-RPC "result".
func parseCodex(c *Config, p Provider, body []byte, now int64) []Observation {
	s := parsers[p.ID]
	top, ok := object(body)
	if !ok {
		return s.failAll(p, ReasonMalformed, now)
	}
	if res, has := object(top["result"]); has {
		top = res
	}
	rl, ok := object(top["rateLimits"])
	if !ok {
		return s.failAll(p, ReasonNoLimits, now)
	}
	return twoWindows(c, p, rl, "primary", "secondary", "usedPercent", "resetsAt", now)
}

// parseOpenRouter reads /credits: {"data":{"total_credits":..,"total_usage":..}}.
func parseOpenRouter(_ *Config, p Provider, body []byte, now int64) []Observation {
	s := parsers[p.ID]
	top, ok := object(body)
	if !ok {
		return s.failAll(p, ReasonMalformed, now)
	}
	data, ok := object(top["data"])
	if !ok {
		return s.failAll(p, ReasonMissing, now)
	}
	ct, ok1 := scalar(data["total_credits"])
	ut, ok2 := scalar(data["total_usage"])
	if !ok1 || !ok2 {
		return s.failAll(p, ReasonMissing, now)
	}
	credits, err1 := ParseMicros(ct)
	usage, err2 := ParseMicros(ut)
	if err1 != nil || err2 != nil {
		return s.failAll(p, ReasonMalformed, now)
	}
	remain := credits - usage
	if remain < 0 {
		remain = 0
	}
	return []Observation{{Provider: p.ID, Bank: p.Bank, Window: WindowCredit, Kind: KindUSDBalance, State: StateOK, RemainMic: remain, ObservedAt: now}}
}

// parseGemini reads {"buckets":[{"modelId":..,"remainingFraction":..,"resetTime":..}]}
// into one model-scoped window per bucket.
func parseGemini(c *Config, p Provider, body []byte, now int64) []Observation {
	s := parsers[p.ID]
	top, ok := object(body)
	if !ok {
		return s.failAll(p, ReasonMalformed, now)
	}
	var buckets []json.RawMessage
	if json.Unmarshal(top["buckets"], &buckets) != nil || len(buckets) == 0 {
		return s.failAll(p, ReasonMissing, now)
	}
	out := make([]Observation, 0, len(buckets))
	for _, b := range buckets {
		m, ok := object(b)
		if !ok {
			out = append(out, unknown(p, KindPct, "", ReasonMalformed, now))
			continue
		}
		window, _ := scalar(m["modelId"])
		window = strings.TrimSpace(window)
		out = append(out, geminiBucket(c, p, window, m, now))
	}
	return out
}

func geminiBucket(c *Config, p Provider, window string, m map[string]json.RawMessage, now int64) Observation {
	if window == "" {
		return unknown(p, KindPct, "", ReasonMalformed, now)
	}
	text, present := scalar(m["remainingFraction"])
	if !present {
		return unknown(p, KindPct, window, ReasonMissing, now)
	}
	top, err := scaled(text, 4)
	if err != nil || top > 10000 {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	rem, err := floorScaled(text, 4)
	if err != nil {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	resets, ok := epoch(m["resetTime"])
	if !ok {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	used := int(10000 - rem)
	if used < c.UtilMin*100 || used > c.UtilMax*100 {
		return unknown(p, KindPct, window, ReasonMalformed, now)
	}
	return Observation{Provider: p.ID, Bank: p.Bank, Window: window, Kind: KindPct, State: StateOK, UsedCP: used, ResetsAt: resets, ObservedAt: now}
}
