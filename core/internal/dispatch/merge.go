package dispatch

import (
	"encoding/json"
	"strings"
)

var (
	mergeableTop  = map[string]bool{"hookSpecificOutput": true, "systemMessage": true, "continue": true, "stopReason": true}
	mergeableHook = map[string]bool{"hookEventName": true, "permissionDecision": true, "permissionDecisionReason": true, "additionalContext": true}
)

type emitter struct {
	source string
	output map[string]any
}

// permissionAnswer is the decision object a PermissionRequest hook prints.
func permissionAnswer(spec map[string]any) (answer map[string]any, deny bool) {
	d, _ := spec["decision"].(map[string]any)
	if spec["hookEventName"] != "PermissionRequest" || (d["behavior"] != "allow" && d["behavior"] != "deny") {
		return nil, false
	}
	return d, d["behavior"] == "deny"
}

func mergeOutputs(items []emitter, contexts []string, drop func(key, source string)) map[string]any {
	hook := map[string]any{}
	var reasons, ctx, messages []string
	decision := ""
	var answer map[string]any
	denied := false
	halted := false
	stopReason := ""
	hasStop := false
	for _, it := range items {
		for k := range it.output {
			if !mergeableTop[k] {
				drop(k, it.source)
			}
		}
		if it.output["continue"] == false {
			halted = true
		}
		if s, ok := it.output["stopReason"].(string); ok && s != "" {
			stopReason, hasStop = s, true
		}
		if s, ok := it.output["systemMessage"].(string); ok && s != "" {
			messages = append(messages, s)
		}
		spec, ok := it.output["hookSpecificOutput"].(map[string]any)
		if !ok {
			continue
		}
		given, deny := permissionAnswer(spec)
		if given != nil && (answer == nil || deny && !denied) {
			answer, denied = given, deny
		}
		for k := range spec {
			if !mergeableHook[k] && (k != "decision" || given == nil) {
				drop("hookSpecificOutput."+k, it.source)
			}
		}
		if _, set := hook["hookEventName"]; !set {
			if s, ok := spec["hookEventName"].(string); ok {
				hook["hookEventName"] = s
			}
		}
		switch spec["permissionDecision"] {
		case "ask":
			decision = "ask"
		case "allow":
			if decision != "ask" {
				decision = "allow"
			}
		}
		if s, ok := spec["permissionDecisionReason"].(string); ok && s != "" {
			reasons = append(reasons, s)
		}
		if s, ok := spec["additionalContext"].(string); ok && s != "" {
			ctx = append(ctx, s)
		}
	}
	ctx = append(ctx, contexts...)
	if decision != "" {
		hook["permissionDecision"] = decision
	}
	if answer != nil {
		hook["decision"] = answer
	}
	if len(reasons) > 0 {
		hook["permissionDecisionReason"] = strings.Join(reasons, " | ")
	}
	if len(ctx) > 0 {
		hook["additionalContext"] = strings.Join(ctx, "\n")
	}
	out := map[string]any{}
	if len(hook) > 0 {
		out["hookSpecificOutput"] = hook
	}
	if len(messages) > 0 {
		out["systemMessage"] = strings.Join(messages, "\n")
	}
	if halted {
		out["continue"] = false
	}
	if hasStop {
		out["stopReason"] = stopReason
	}
	return out
}

type dialect struct {
	asks  bool
	deny  func(event, reason string) map[string]any
	allow func(event string, merged map[string]any) map[string]any
}

func hookDeny(event, reason string) map[string]any {
	return map[string]any{"hookSpecificOutput": map[string]any{
		"hookEventName": event, "permissionDecision": "deny", "permissionDecisionReason": reason,
	}}
}

func passThrough(event string, merged map[string]any) map[string]any {
	if len(merged) == 0 {
		return nil
	}
	if h, ok := merged["hookSpecificOutput"].(map[string]any); ok {
		if _, set := h["hookEventName"]; !set {
			h["hookEventName"] = event
		}
	}
	return merged
}

// A clean Antigravity pass must have an empty response.
var dialects = map[string]*dialect{
	"exit-2": {asks: true,
		deny: func(event, reason string) map[string]any {
			if event == "PreToolUse" || event == "PermissionRequest" {
				return hookDeny(event, reason)
			}
			return map[string]any{"decision": "block", "reason": reason}
		},
		allow: passThrough,
	},
	"permissionDecision-json": {asks: true, deny: hookDeny, allow: passThrough},
	"decision-json": {
		deny: func(_, reason string) map[string]any {
			return map[string]any{"decision": "deny", "reason": reason}
		},
		allow: func(string, map[string]any) map[string]any { return nil },
	},
}

// Refusal is the decision object that denies event for harness.
func Refusal(harness, event, reason string) []byte {
	return encode(dialects[harnessDialects[harness]].deny(event, reason))
}

func encode(v map[string]any) []byte {
	if v == nil {
		return nil
	}
	b, err := json.Marshal(v)
	if err != nil {
		return nil
	}
	return append(b, '\n')
}
