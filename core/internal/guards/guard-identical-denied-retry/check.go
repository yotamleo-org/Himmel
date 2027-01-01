// Package identicalretry answers only when a call has no command or no
// regular transcript. Bash reads the transcript and judges repeated denials.
package identicalretry

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

// Check preserves physical path resolution and defers paths that jq @tsv would escape.
func Check(input guards.Input) (guards.Decision, error) {
	call, ok := input.Call()
	if !ok || call.Tool != "Bash" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	switch command.Kind {
	case hookjson.Null, hookjson.False:
		return guards.Decision{}, nil
	case hookjson.String:
		if command.Text == "" {
			return guards.Decision{}, nil
		}
	default:
		return guards.Decision{}, guards.ErrNoAnswer
	}
	transcript := call.Doc.Fields["transcript_path"]
	if transcript.Kind == hookjson.Null || transcript.Kind == hookjson.False {
		return guards.Decision{}, nil
	}
	if transcript.Kind != hookjson.String || strings.ContainsAny(transcript.Text, "\\\t\n\r\x00") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	path := transcript.Text
	if path == "" {
		return guards.Decision{}, nil
	}
	if !filepath.IsAbs(path) {
		path = input.Dir + "/" + path
	}
	info, err := os.Stat(path)
	if errors.Is(err, fs.ErrNotExist) || (err == nil && !info.Mode().IsRegular()) {
		return guards.Decision{}, nil
	}
	return guards.Decision{}, guards.ErrNoAnswer
}
