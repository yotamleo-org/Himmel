// Package mergecompound handles the neutral paths of guard-merge-compound.sh
// that do not need shell scanning or discovery of the primary checkout.
package mergecompound

import (
	"bytes"
	"regexp"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

const relativeCommand = "bash scripts/handover/merge-on-green.sh"

var bareRelative = regexp.MustCompile("^" + regexp.QuoteMeta(relativeCommand) + "( +[A-Za-z0-9._/+=:@%,-]+)*$")

func Check(input guards.Input) (guards.Decision, error) {
	if !bytes.Contains(input.Payload, []byte("merge-on-green")) {
		return guards.Decision{}, nil
	}
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	call, ok := input.Call()
	if !ok {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	// The script reads command only. The shared decoder also accepts cmd.
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String || !strings.Contains(command.Text, "merge-on-green.sh") {
		return guards.Decision{}, nil
	}
	if bareRelative.MatchString(strings.Trim(command.Text, " \t\r\n")) {
		return guards.Decision{}, nil
	}
	return guards.Decision{}, guards.ErrNoAnswer
}
