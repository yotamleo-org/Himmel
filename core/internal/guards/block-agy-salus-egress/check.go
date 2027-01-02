// Package agysalus answers for scripts/hooks/block-agy-salus-egress.sh when a
// shell command names none of its network programs. The script decides about
// every other call.
package agysalus

import (
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

var network = []string{"git push", "git remote add", "git remote set-url", "curl ", "wget ", "scp ", "rclone ", "gh pr create"}

func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("block-agy-salus-egress: ", &d, &err)
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	call, ok := input.Call()
	if !ok || call.Tool != "Bash" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"].Text
	if shell.LocaleFrom(input.Env).Unsure(command) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	flat := strings.ReplaceAll(command, "\t", " ")
	for strings.Contains(flat, "  ") {
		flat = strings.ReplaceAll(flat, "  ", " ")
	}
	for _, name := range network {
		if strings.Contains(flat, name) {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	return guards.Decision{}, nil
}
