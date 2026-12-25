package dispatch

import (
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
)

type toolEntry struct {
	Claude string            `json:"claude"`
	Keys   map[string]string `json:"keys"`
}

type Harness struct {
	ID          string  `json:"id"`
	Complete    bool    `json:"complete"`
	DenyDialect *string `json:"deny_dialect"`
	ToolMap     struct {
		Tools map[string]toolEntry `json:"tools"`
	} `json:"tool_map"`
	EventMap map[string]string `json:"event_map"`
}

var safeHarnessID = regexp.MustCompile(`^[a-z][a-z0-9_-]*$`)

func DecodeHarness(id string, raw []byte) (*Harness, error) {
	var h Harness
	if err := json.Unmarshal(raw, &h); err != nil {
		return nil, fmt.Errorf("harness %s: %w", id, err)
	}
	if h.ID != id {
		return nil, fmt.Errorf("harness %s: the descriptor names itself %q", id, h.ID)
	}
	if !h.Complete || h.DenyDialect == nil || dialects[*h.DenyDialect] == nil {
		return nil, fmt.Errorf("harness %s has no deny dialect the core speaks; refusing", id)
	}
	return &h, nil
}

func (h *Harness) CanonicalEvent(event string) (string, error) {
	if event == "pre-commit" || event == "commit-msg" || event == "pre-push" || (event == "PermissionRequest" || event == "PreCompact") && h.ID == "claude" {
		return event, nil
	}
	if _, ok := h.EventMap[event]; ok {
		return event, nil
	}
	for canonical, native := range h.EventMap {
		if native == event {
			return canonical, nil
		}
	}
	return "", fmt.Errorf("harness %s does not map event %q", h.ID, event)
}

var harnessDialects = map[string]string{"claude": "exit-2", "codex": "permissionDecision-json", "antigravity": "decision-json"}

func sessionID(raw []byte) (string, error) {
	var in map[string]any
	if json.Unmarshal(raw, &in) != nil || in == nil {
		return "", errors.New("expected a JSON object")
	}
	return sessionFrom(in)
}

func sessionFrom(in map[string]any) (string, error) {
	sid, a, err := optionalString(in, "session_id")
	if err != nil {
		return "", err
	}
	cid, b, err := optionalString(in, "conversationId")
	if err != nil {
		return "", err
	}
	id, err := agree(sid, a, cid, b, "session id")
	if err == nil && id == "" {
		err = errors.New("missing session id")
	}
	return id, err
}

type Call struct {
	Raw     []byte
	Input   map[string]any
	Member  []byte
	RawTool string
	Tool    string
	Command string
	File    string
	Cwd     string
	Session string
}

var toolEvents = map[string]bool{"PreToolUse": true, "PostToolUse": true, "PostToolUseFailure": true, "PermissionRequest": true}

func optionalString(in map[string]any, key string) (string, bool, error) {
	v, has := in[key]
	if !has {
		return "", false, nil
	}
	s, ok := v.(string)
	if !ok {
		return "", true, fmt.Errorf("%s is not a string", key)
	}
	return s, true, nil
}

func agree(a string, hasA bool, b string, hasB bool, what string) (string, error) {
	if hasA && hasB && a != b {
		return "", fmt.Errorf("the payload names two different %ss", what)
	}
	if hasA {
		return a, nil
	}
	return b, nil
}

// Match RawTool against the index and pass canonical names to guards.
func (h *Harness) Normalize(raw []byte, nativeEvent, event string) (Call, error) {
	c := Call{Raw: raw, Member: raw}
	var v any
	if err := json.Unmarshal(raw, &v); err != nil {
		return c, errors.New("the payload is not valid JSON")
	}
	in, ok := v.(map[string]any)
	if !ok || in == nil {
		return c, errors.New("the payload is not a JSON object")
	}
	c.Input = in
	var err error
	if c.Session, err = sessionFrom(in); err != nil {
		return c, err
	}
	if name, has, optionalStringErr := optionalString(in, "hook_event_name"); optionalStringErr != nil {
		return c, optionalStringErr
	} else if has && name != nativeEvent && name != event {
		return c, fmt.Errorf("the payload is for event %q, not %q", name, nativeEvent)
	}
	if c.Cwd, _, err = optionalString(in, "cwd"); err != nil {
		return c, err
	}
	changed := false
	if tc, has := in["toolCall"]; has {
		call, ok := tc.(map[string]any)
		if !ok {
			return c, errors.New("toolCall is not an object")
		}
		name, hasName, optionalStringErr := optionalString(call, "name")
		if optionalStringErr != nil {
			return c, fmt.Errorf("toolCall.%w", optionalStringErr)
		}
		tn, hasTN, optionalStringErr := optionalString(in, "tool_name")
		if optionalStringErr != nil {
			return c, optionalStringErr
		}
		if _, agreeErr := agree(tn, hasTN, name, hasName, "tool name"); agreeErr != nil {
			return c, agreeErr
		}
		if _, hasInput := in["tool_input"]; hasTN || hasInput {
			return c, errors.New("mixed tool envelopes")
		}
		in["tool_name"], in["tool_input"] = call["name"], call["args"]
		changed = true
	}
	name, named, err := optionalString(in, "tool_name")
	if err != nil {
		return c, err
	}
	c.RawTool = name
	if in["toolInputTruncated"] == true && named && event != "PostToolUse" && event != "PostToolUseFailure" {
		return c, errors.New("the harness marked this tool input truncated")
	}
	ti, hasTI := in["tool_input"]
	input, inputOK := ti.(map[string]any)
	if toolEvents[event] {
		if name == "" {
			return c, fmt.Errorf("a %s payload carries no tool name", event)
		}
		if !hasTI || !inputOK {
			return c, fmt.Errorf("a %s payload carries no tool_input object", event)
		}
	}
	if e, ok := h.ToolMap.Tools[name]; ok && e.Claude != "" {
		if e.Claude != name {
			in["tool_name"] = e.Claude
			changed = true
		}
		if inputOK && len(e.Keys) > 0 {
			for from, to := range e.Keys {
				if val, has := input[from]; has {
					if _, clash := input[to]; clash {
						return c, fmt.Errorf("tool_input carries both %s and %s", from, to)
					}
					delete(input, from)
					input[to] = val
					changed = true
				}
			}
		}
	}
	if changed {
		b, marshalErr := json.Marshal(in)
		if marshalErr != nil {
			return c, marshalErr
		}
		c.Member = b
	}
	c.Tool, _ = in["tool_name"].(string)
	if inputOK {
		c.Command, _, err = optionalString(input, "command")
		if err != nil || (toolEvents[event] && c.Tool == "Bash" && c.Command == "") {
			return c, errors.New("invalid command")
		}
		c.File, _, err = optionalString(input, "file_path")
		if err != nil {
			return c, err
		}
	}
	return c, nil
}

func (c Call) withCommand(command string) (Call, error) {
	var in map[string]any
	if err := json.Unmarshal(c.Member, &in); err != nil {
		return c, err
	}
	ti, ok := in["tool_input"].(map[string]any)
	if !ok {
		return c, errors.New("no tool_input")
	}
	ti["command"] = command
	b, err := json.Marshal(in)
	if err != nil {
		return c, err
	}
	c.Member, c.Command = b, command
	return c, nil
}

const envValueMax = 64 << 10

var stripped = map[string]bool{
	"SHELLOPTS": true, "BASHOPTS": true, "PS4": true, "CDPATH": true,
	"HIMMEL_GUARD_ID": true, "HIMMEL_GUARD_WORKFLOW_KEY": true,
	"HIMMEL_ENGINE": true, "HIMMEL_GUARD_MODE": true, "HIMMEL_HOOK_PAYLOAD_TRUNCATED": true, "LC_COLLATE": true,
	"HIMMEL_HOOK_INTEGRITY_BYPASS_OK": true,
	"HIMMEL_HOOK_EVENT":               true, "HIMMEL_HOOK_TOOL": true, "HIMMEL_HOOK_COMMAND": true, "HIMMEL_HOOK_FILE_PATH": true, "HIMMEL_HOOK_CWD": true,
}

// Replace inherited mode and payload variables. Only runMember softens a deny.
func hookEnv(base []string, project, event string, c Call) []string {
	var env []string
	hasLCAll := false
	for _, kv := range base {
		k, _, _ := strings.Cut(kv, "=")
		switch {
		case k == "LC_ALL":
			hasLCAll = true
		case k == "CLAUDE_PROJECT_DIR" && project != "":
		case !stripped[k] && !strings.HasPrefix(k, "BASH_FUNC_") && k != "BASH_ENV" && k != "ENV":
			env = append(env, kv)
		}
	}
	env = append(env, "LC_COLLATE=C", "HIMMEL_ENGINE=core", "HIMMEL_GUARD_MODE=enforce")
	if hasLCAll {
		env = append(env, "LC_ALL=C")
	}
	if project != "" {
		env = append(env, "CLAUDE_PROJECT_DIR="+project)
	}
	truncated := false
	for _, kv := range [][2]string{{"EVENT", event}, {"TOOL", c.Tool}, {"COMMAND", c.Command}, {"FILE_PATH", c.File}, {"CWD", c.Cwd}} {
		if len(kv[1]) > envValueMax {
			truncated = true
			continue
		}
		env = append(env, "HIMMEL_HOOK_"+kv[0]+"="+kv[1])
	}
	if truncated {
		env = append(env, "HIMMEL_HOOK_PAYLOAD_TRUNCATED=1")
	}
	return env
}

// Parallel members share the hook environment, but each owns its guard identity.
func memberEnv(base []string, m member) []string {
	return append(slices.Clip(base), "HIMMEL_GUARD_ID="+m.guard, "HIMMEL_GUARD_WORKFLOW_KEY="+m.legacyKey)
}
