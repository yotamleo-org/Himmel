// Package dockerprivesc answers for scripts/hooks/block-docker-privesc.sh when
// the call cannot name docker or podman. The script judges every other call.
package dockerprivesc

import (
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("block-docker-privesc: ", &d, &err)
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	call, ok := input.Call()
	if !ok {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if call.Tool != "Bash" && call.Tool != "PowerShell" {
		return guards.Decision{}, nil
	}
	args := call.Doc.Fields["tool_input"]
	cmd := args.Fields["command"].Text
	if cmd == "" {
		return guards.Decision{}, nil
	}
	if shell.LocaleFrom(input.Env).Unsure(cmd) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	// As the script reads it: continuations, quotes and backslashes removed.
	bare := strings.NewReplacer("'", "", `"`, "", `\`, "").Replace(strings.ReplaceAll(cmd, "\\\n", ""))
	if strings.Contains(bare, "docker") || strings.Contains(bare, "podman") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
