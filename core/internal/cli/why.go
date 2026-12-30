package cli

import (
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
	words := strings.Fields(fmt.Sprint(cause))
	for i, word := range words {
		bare := strings.Trim(word, `.,:;()[]{}"'`+"`")
		if strings.ContainsAny(bare, `/\`) || len(bare) > 2 && strings.Contains(call, bare) {
			words[i] = "..."
		}
	}
	why := strings.Join(words, " ")
	if len(why) > 200 {
		why = why[:200]
	}
	_ = os.WriteFile(at, []byte(port+"\n"+why+"\n"), 0o600)
}
