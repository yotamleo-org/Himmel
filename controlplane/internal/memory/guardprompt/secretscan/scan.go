// Package secretscan checks final, in-memory payloads without invoking hooks.
package secretscan

import (
	_ "embed"
	"encoding/json"
	"math"
	"regexp"
	"strings"
	"unicode/utf8"
)

// Refusal is the entire error response. Never retain the matched text.
type Refusal struct {
	Code    string `json:"code"`
	Pattern string `json:"pattern,omitempty"`
	Line    int    `json:"line,omitempty"`
}

func (*Refusal) StatusCode() int { return 422 }
func (r *Refusal) Error() string { return r.Code }

//go:embed patterns.json
var patterns []byte

type rule struct {
	Name, Match string
	re          *regexp.Regexp
}

var rules = compile(patterns)

func compile(data []byte) []rule {
	var table []rule
	if json.Unmarshal(data, &table) != nil || len(table) != 13 {
		return nil
	}
	for i, p := range table {
		re, err := regexp.Compile(p.Match)
		if err != nil || p.Name == "" || re.MatchString("") {
			return nil
		}
		table[i].re = re
	}
	return table
}

// fixturePrefix starts a made-up test token.
const fixturePrefix = "ghp_HIMMELFIXTURE"

// Check reports the first affected line, numbered from one. Refuse invalid
// UTF-8 before a JSON serializer could replace bytes after the scan.
func Check(text string) *Refusal {
	return scan(text, rules)
}

func scan(text string, table []rule) *Refusal {
	if len(table) == 0 || !utf8.ValidString(text) {
		return &Refusal{Code: "scanner_failed"}
	}
	number := 0
	for line := range strings.SplitSeq(text, "\n") {
		number++
		for _, p := range table {
			for rest := line; ; {
				loc := p.re.FindStringIndex(rest)
				if loc == nil {
					break
				}
				match := rest[loc[0]:loc[1]]
				// Exempt only the fixture prefix: whatever is glued after it is rescanned.
				if (p.Name == "github" || p.Name == "high_entropy") && strings.HasPrefix(match, fixturePrefix) {
					rest = rest[loc[0]+len(fixturePrefix):]
					continue
				}
				if p.Name == "high_entropy" && entropy(match) < 4.5 {
					rest = rest[loc[1]:]
					continue
				}
				return &Refusal{Code: "secret_in_prompt", Pattern: p.Name, Line: number}
			}
		}
	}
	return nil
}

// Shannon bits per ASCII character. The threshold excludes hex digests
// (at most four bits) such as the prompt_digest in every ticket.
func entropy(s string) float64 {
	var counts [128]int
	for i := range len(s) {
		counts[s[i]]++
	}
	var bits float64
	for _, n := range counts {
		if n > 0 {
			p := float64(n) / float64(len(s))
			bits -= p * math.Log2(p)
		}
	}
	return bits
}
