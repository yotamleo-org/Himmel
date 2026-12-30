package cli

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync/atomic"

	"himmel/core/internal/dispatch"
)

var asked atomic.Pointer[string]

const whyVar = "HIMMEL_ENTRY_WHY="

func writeWhy(env []string, cause any) {
	at := ""
	for _, pair := range env {
		if value, found := strings.CutPrefix(pair, whyVar); found {
			at = value
		}
	}
	if at == "" {
		return
	}
	port := "-"
	if running := dispatch.Running.Load(); running != nil {
		port = *running
	}
	call := ""
	if payload := asked.Load(); payload != nil {
		call = *payload
	}
	said := call + "\n" + decoded(call)
	words := strings.Fields(fmt.Sprint(cause))
	for i, word := range words {
		bare := strings.Trim(word, `.,:;()[]{}"'`+"`")
		if strings.ContainsAny(bare, `/\`) || len(bare) > 2 && strings.Contains(said, bare) {
			words[i] = "..."
		}
	}
	why := strings.Join(words, " ")
	if len(why) > 200 {
		why = why[:200]
	}
	_ = os.WriteFile(at, []byte(port+"\n"+why+"\n"), 0o600)
}

func decoded(payload string) string {
	var value any
	if json.Unmarshal([]byte(payload), &value) != nil {
		return ""
	}
	var texts []string
	var walk func(any)
	walk = func(v any) {
		switch t := v.(type) {
		case string:
			texts = append(texts, t)
		case []any:
			for _, item := range t {
				walk(item)
			}
		case map[string]any:
			for key, item := range t {
				texts = append(texts, key)
				walk(item)
			}
		}
	}
	walk(value)
	return strings.Join(texts, "\n")
}
