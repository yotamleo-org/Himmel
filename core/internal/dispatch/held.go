package dispatch

import (
	"fmt"
	"strings"

	"himmel/core/internal/chain"
	"himmel/core/internal/jsvalue"
)

type answered struct {
	source string
	object jsvalue.Value
	raw    string
}

// held is what the checks of an entry that allows the call have written. It
// is given out when the last check has ended.
type held struct {
	answers []answered
	plain   string
	stderr  strings.Builder
}

func (h *held) add(base string, out chain.Result) {
	if object, whole := jsvalue.ParseObject([]byte(out.Stdout)); whole {
		h.answers = append(h.answers, answered{base, object, out.Stdout})
	} else if chain.Trim(out.Stdout) != "" {
		h.stderr.WriteString(out.Stdout)
		if !strings.HasSuffix(out.Stdout, "\n") {
			h.stderr.WriteByte('\n')
		}
	}
	h.stderr.WriteString(out.Stderr)
}

// addLone takes the output of an entry's only check: it stays on the check's
// own channels. After these two events plain text is context for the session.
func (h *held) addLone(event, base string, out chain.Result) {
	_, whole := jsvalue.ParseObject([]byte(out.Stdout))
	switch {
	case whole:
	case event != "SessionStart" && event != "UserPromptSubmit":
		h.plain, out.Stdout = out.Stdout, ""
	case chain.Trim(out.Stdout) != "":
		specific, object := jsvalue.Object(), jsvalue.Object()
		specific.Set("hookEventName", jsvalue.String(event))
		specific.Set("additionalContext", jsvalue.String(strings.TrimSuffix(out.Stdout, "\n")))
		object.Set("hookSpecificOutput", specific)
		out.Stdout = object.String() + "\n"
	}
	h.add(base, out)
}

func (h *held) give() (stdout []byte, stderr string) {
	switch len(h.answers) {
	case 0:
		return []byte(h.plain), h.stderr.String()
	case 1:
		return []byte(h.answers[0].raw), h.stderr.String()
	}
	merged := mergeAnswers(h.answers, func(key, source string) {
		fmt.Fprintf(&h.stderr, "run-hook-with-bash: chain: dropping unmergeable key %s from %s\n", key, source)
	})
	return []byte(merged.String() + "\n"), h.stderr.String()
}

// mergeAnswers joins the answers of several checks as the runner's
// mergeHookOutputs does. The answer to a permission request is kept.
func mergeAnswers(answers []answered, drop func(key, source string)) jsvalue.Value {
	hook, out := jsvalue.Object(), jsvalue.Object()
	var reasons, contexts, messages []string
	decision, stopReason := "", ""
	var permission *jsvalue.Value
	permissionDenied, halted := false, false
	for _, a := range answers {
		for _, key := range a.object.Keys() {
			if !mergeableTop[key] {
				drop(key, a.source)
			}
		}
		if v, _ := a.object.Get("continue"); v.Is(false) {
			halted = true
		}
		if s := textOf(a.object, "stopReason"); s != "" {
			stopReason = s
		}
		if s := textOf(a.object, "systemMessage"); s != "" {
			messages = append(messages, s)
		}
		specific, _ := a.object.Get("hookSpecificOutput")
		if !specific.IsObject() {
			continue
		}
		given, behavior := permissionOf(specific)
		if given != nil && (permission == nil || behavior == "deny" && !permissionDenied) {
			permission, permissionDenied = given, behavior == "deny"
		}
		for _, key := range specific.Keys() {
			if !mergeableHook[key] && (key != "decision" || given == nil) {
				drop("hookSpecificOutput."+key, a.source)
			}
		}
		if name, isText := field(specific, "hookEventName"); isText && textOf(hook, "hookEventName") == "" {
			hook.Set("hookEventName", jsvalue.String(name))
		}
		switch d := textOf(specific, "permissionDecision"); {
		case d == "ask", d == "allow" && decision != "ask":
			decision = d
		}
		if s := textOf(specific, "permissionDecisionReason"); s != "" {
			reasons = append(reasons, s)
		}
		if s := textOf(specific, "additionalContext"); s != "" {
			contexts = append(contexts, s)
		}
	}
	if decision != "" {
		hook.Set("permissionDecision", jsvalue.String(decision))
	}
	if permission != nil {
		hook.Set("decision", *permission)
	}
	if len(reasons) > 0 {
		hook.Set("permissionDecisionReason", jsvalue.String(strings.Join(reasons, " | ")))
	}
	if len(contexts) > 0 {
		hook.Set("additionalContext", jsvalue.String(strings.Join(contexts, "\n")))
	}
	if !hook.Empty() {
		out.Set("hookSpecificOutput", hook)
	}
	if len(messages) > 0 {
		out.Set("systemMessage", jsvalue.String(strings.Join(messages, "\n")))
	}
	if halted {
		out.Set("continue", jsvalue.Bool(false))
	}
	if stopReason != "" {
		out.Set("stopReason", jsvalue.String(stopReason))
	}
	return out
}

func permissionOf(specific jsvalue.Value) (answer *jsvalue.Value, behavior string) {
	given, _ := specific.Get("decision")
	behavior = textOf(given, "behavior")
	if textOf(specific, "hookEventName") != "PermissionRequest" || behavior != "allow" && behavior != "deny" {
		return nil, ""
	}
	return &given, behavior
}

func field(v jsvalue.Value, key string) (string, bool) {
	item, _ := v.Get(key)
	return item.Text()
}

func textOf(v jsvalue.Value, key string) string {
	s, _ := field(v, key)
	return s
}
