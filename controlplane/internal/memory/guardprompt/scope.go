package guardprompt

import (
	"errors"
	"path"
	"strings"
	"unicode/utf8"
)

// ProfileFolder maps a profile identity to a folder independently of harness.
func ProfileFolder(root, identity string) (string, error) {
	kind, name, _ := strings.Cut(identity, ":")
	if (kind != "builtin" && kind != "custom") || name == "" || name == "." || name == ".." || strings.ContainsAny(name, "/\\:") {
		return "", errors.New("invalid profile identity")
	}
	return path.Join(root, "profile", kind, name), nil
}

type Estimate struct {
	Scope  string `json:"scope"`
	Bytes  int    `json:"bytes"`
	Tokens int    `json:"tokens"`
	Basis  string `json:"basis"`
}

// RenderEstimate budgets the supplied profile index, not the guardrail
// prompt. Count line separators against the byte limit and never split a rune.
func RenderEstimate(identity, index string) (string, Estimate, error) {
	if _, err := ProfileFolder("", identity); err != nil {
		return "", Estimate{}, err
	}
	var out strings.Builder
	lines, chars := 0, 0
	for _, r := range index {
		if lines == 20 {
			break
		}
		if r != '\n' && chars == 200 {
			continue
		}
		if out.Len()+utf8.RuneLen(r) > 4096 {
			break
		}
		out.WriteRune(r)
		chars++
		if r == '\n' {
			lines++
			chars = 0
		}
	}
	n := out.Len()
	return out.String(), Estimate{identity, n, (n + 3) / 4, "estimate"}, nil
}
