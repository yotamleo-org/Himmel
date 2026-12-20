// Package classify provides advisory, sentence-level memory classification.
// It never consults the host's PATH, resolves domains or runs a command.
package classify

import (
	_ "embed"
	"encoding/json"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	Memory        = "memory"
	Candidate     = "guardrail_candidate"
	Mixed         = "mixed"
	Unenforceable = "unenforceable_rule"
)

type Result struct {
	Class       string
	Sentences   []Sentence
	Suggestions []int // zero-based candidate sentence positions, in source order
}

type Sentence struct {
	Text    string
	Signals []string
	Score   int
	Intent  string
	Class   string
}

// Classify applies A.5 independently to each sentence, then folds the classes.
func Classify(body string) Result {
	result := Result{Class: Memory}
	for line := range strings.SplitSeq(body, "\n") {
		for rest := strings.TrimSpace(line); rest != ""; {
			var text string
			text, rest = nextSentence(rest)
			if strings.Trim(text, ".!?") == "" {
				continue
			}
			s := classifySentence(text)
			if s.Class == Candidate {
				result.Suggestions = append(result.Suggestions, len(result.Sentences))
			} else if s.Class == Unenforceable {
				result.Class = Unenforceable
			}
			result.Sentences = append(result.Sentences, s)
		}
	}
	if len(result.Suggestions) > 0 {
		result.Class = Mixed
		if len(result.Suggestions) == len(result.Sentences) {
			result.Class = Candidate
		}
	}
	return result
}

// Strip a list prefix before looking for terminators so "1." is never
// classified as a sentence of its own.
func nextSentence(rest string) (string, string) {
	if m := marker.FindStringIndex(rest); m != nil {
		rest = strings.TrimSpace(rest[m[1]:])
	}
	for i, c := range rest {
		if c == '.' || c == '!' || c == '?' {
			next, _ := utf8.DecodeRuneInString(rest[i+1:])
			if unicode.IsSpace(next) {
				return rest[:i+1], strings.TrimSpace(rest[i+1:])
			}
		}
	}
	return rest, ""
}

//go:embed commands.json
var commandData []byte

func commandPattern() *regexp.Regexp {
	var heads []string
	if err := json.Unmarshal(commandData, &heads); err != nil {
		panic(err)
	}
	for i, head := range heads {
		heads[i] = regexp.QuoteMeta(head)
	}
	return words(strings.Join(heads, "|"))
}

const boundary = `[^\pL\pM\pN_]`

func words(pattern string) *regexp.Regexp {
	return regexp.MustCompile("(^|" + boundary + ")(" + pattern + ")($|" + boundary + ")")
}

var (
	marker       = regexp.MustCompile(`^([-*]|[0-9]+\.)([\s\pZ\x85]|$)`)
	imperative   = regexp.MustCompile("^(always|never|do not|must|ask before|confirm before|require|refuse|block)($|" + boundary + ")")
	irreversible = words("undo|undone|irreversible|destructive")
	outward      = words("delete|drop|wipe|overwrite|force|production|deploy|publish|send|merge|push|pay")
	secret       = words(`secret|token|credential|password|api key|private key|dotenv|\.env`)
	approval     = words("ask|confirm|approval|sign-off|permission")
	descriptive  = words("is|are|live in|lives in|uses|use|means")
	softener     = words("prefer|usually|when possible|try to")
	lesson       = words("we learned|last time|turned out")

	command   = commandPattern()
	backticks = regexp.MustCompile("`[^`]*[^` ]+[^`]*`")
	glob      = regexp.MustCompile(`\S+\*|\*\S+|\S+\?\S+|\S+\[[^] ]+\]|\[[^] ]+\]\S+`)
	domain    = regexp.MustCompile(`(^|[^.\pL\pM\pN_-])([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}($|[^\pL\pM\pN_-])`)

	read       = words("read|print|cat|log")
	merge      = words("merge|push")
	gate       = words("review|ci|approval")
	mainBranch = words("main|default branch")
	change     = words("commit|push|edit")
	send       = words("send|upload|post")
	external   = words("external|externally")
)

func hasGlob(text string) bool {
	for token := range strings.FieldsSeq(text) {
		token = strings.TrimRight(token, ".!,")
		// Paired Markdown emphasis alone does not identify a path.
		if strings.HasPrefix(token, "*") && strings.HasSuffix(token, "*") && !strings.ContainsAny(token, "/.") {
			continue
		}
		if glob.MatchString(token) {
			return true
		}
	}
	return false
}

func classifySentence(text string) Sentence {
	t := strings.ToLower(strings.Join(strings.Fields(text), " "))
	modal := imperative.MatchString(t)
	hard := irreversible.MatchString(t)
	sensitive := secret.MatchString(t)
	ask := approval.MatchString(t)
	host := domain.MatchString(t)
	observable := host || command.MatchString(t) || backticks.MatchString(t) || hasGlob(t)

	s := Sentence{Text: text, Class: Memory}
	add := func(id string, weight int, matched bool) {
		if matched {
			s.Signals = append(s.Signals, id)
			s.Score += weight
		}
	}
	add("S1", 3, modal)
	add("S2", 2, hard || sensitive || outward.MatchString(t))
	add("S3", 2, observable)
	add("S4", 1, ask)
	add("N1", -3, !modal && descriptive.MatchString(t))
	add("N2", -2, softener.MatchString(t))
	add("N3", -2, lesson.MatchString(t))

	// A sentence has one suggestion at most. Break intent ties in A.5 table order.
	switch {
	case ask && hard:
		s.Intent = "approval.irreversible"
	case sensitive && read.MatchString(t):
		s.Intent = "secrets.read"
	case merge.MatchString(t) && gate.MatchString(t):
		s.Intent = "merge.gate"
	case mainBranch.MatchString(t) && change.MatchString(t):
		s.Intent = "main.protect"
	case send.MatchString(t) && (host || external.MatchString(t)):
		s.Intent = "egress.send"
	}
	mapped := observable || s.Intent != ""
	switch {
	case modal && s.Score >= 5 && mapped:
		s.Class = Candidate
	case modal && s.Score >= 3 && !mapped:
		s.Class = Unenforceable
	}
	return s
}
