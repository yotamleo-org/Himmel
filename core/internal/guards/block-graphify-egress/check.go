// Package graphify answers only for a command that does not name graphify, also
// not in pieces. The script decides about every other command.
package graphify

import (
	"bytes"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

var plain = strings.NewReplacer("\\\n", "", "'", "", `"`, "", `\`, "")

// Check reads the command without its quotes, as the script's first test does.
// Without jq the script refuses a call whose raw text names graphify anywhere.
func Check(input guards.Input) (guards.Decision, error) {
	call, ok := input.Call()
	if !ok || bytes.Contains(input.Payload, []byte("graphify")) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if call.Tool != "Bash" {
		return guards.Decision{}, nil
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if strings.Contains(command.Text, "rtk") || strings.Contains(strings.ToLower(plain.Replace(command.Text)), "graphify") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
