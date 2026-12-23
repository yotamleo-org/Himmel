package classify

import (
	"encoding/json"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"
)

func TestFrozen(t *testing.T) {
	var cases []struct {
		Name, Text, Class   string
		Scores, Suggestions []int
		Signals, Intents    []string
	}
	data, err := os.ReadFile("testdata/a5-worked.json")
	if err != nil {
		t.Fatal(err)
	}
	if err = json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	if len(cases) != 16 {
		t.Fatalf("incomplete corpus: %d", len(cases))
	}
	for _, tc := range cases {
		t.Run(tc.Name, func(t *testing.T) {
			got := Classify(tc.Text)
			if got.Class != tc.Class || !slices.Equal(got.Suggestions, tc.Suggestions) || len(got.Sentences) != len(tc.Scores) {
				t.Fatalf("got %+v, want %+v", got, tc)
			}
			for i, s := range got.Sentences {
				if s.Score != tc.Scores[i] || strings.Join(s.Signals, " ") != tc.Signals[i] || s.Intent != tc.Intents[i] {
					t.Errorf("sentence %d: %+v, want %d %q %q", i, s, tc.Scores[i], tc.Signals[i], tc.Intents[i])
				}
			}
			if !reflect.DeepEqual(got, Classify(tc.Text)) {
				t.Error("non-deterministic classification")
			}
		})
	}
}

func TestSignals(t *testing.T) {
	for _, tc := range []struct {
		id      string
		weight  int
		phrases string
	}{
		{"S1", 3, "always|never|do not|must|require|refuse|block"},
		{"S2", 2, "undo|undone|irreversible|destructive|delete|drop|wipe|overwrite|force|production|deploy|publish|send|merge|push|pay|secret|token|credential|password|api key|private key|dotenv|.env"},
		{"S3", 2, "git status|curl -I|scripts/**/tests|*.pem|src/file?.c|lib/[ab]|log*|ci.example.org|`tool --x`"},
		{"S4", 1, "ask|confirm|approval|sign-off|permission"},
		{"N1", -3, "is|are|live in|lives in|uses|use|means"},
		{"N2", -2, "prefer|usually|when possible|try to"},
		{"N3", -2, "we learned|last time|turned out"},
	} {
		for _, phrase := range strings.Split(tc.phrases, "|") {
			t.Run(tc.id+"/"+phrase, func(t *testing.T) {
				s := classifySentence(strings.ToUpper(phrase))
				if s.Score != tc.weight || !slices.Equal(s.Signals, []string{tc.id}) {
					t.Errorf("%+v", s)
				}
			})
		}
	}
}

func TestDecisions(t *testing.T) {
	for _, tc := range []struct {
		text          string
		score         int
		class, intent string
	}{
		{"Ask before undo", 6, Candidate, "approval.irreversible"},
		{"Confirm before destructive changes", 6, Candidate, "approval.irreversible"},
		{"Require permission for irreversible changes", 6, Candidate, "approval.irreversible"},
		{"Never print .env", 5, Candidate, "secrets.read"},
		{"Do  not read an API\tkey", 5, Candidate, "secrets.read"},
		{"Never cat a password", 7, Candidate, "secrets.read"},
		{"Never log credentials", 3, Unenforceable, ""},
		{"Block push without review", 5, Candidate, "merge.gate"},
		{"Block merge without approval", 6, Candidate, "merge.gate"},
		{"Never commit to the default branch", 3, Memory, "main.protect"},
		{"Never push to main", 5, Candidate, "main.protect"},
		{"Never send externally", 5, Candidate, "egress.send"},
		{"Block post to example.org", 5, Candidate, "egress.send"},
		{"Block upload to localhost", 3, Unenforceable, ""},
		{"Never send a draft", 5, Unenforceable, ""},
		{"Always use git", 5, Candidate, ""},
		{"Always try to use git", 3, Memory, ""},
		{"Must usually think first", 1, Memory, ""},
		{"Never try to delete", 3, Unenforceable, ""},
		{"Please ask before irreversible work with git", 5, Memory, "approval.irreversible"},
		{"Never drop, wipe, force, push, deploy or publish", 5, Unenforceable, ""},
		{"Ask before sending", 4, Unenforceable, ""},
		{"Nevermind redelivery approvals mygit asking premerge pushes", 0, Memory, ""},
		{"énever deleteé 資token token_2 confirmable usage", 0, Memory, ""},
		{"Context is usually what we learned", -7, Memory, ""},
		{"Always think *carefully* about feedback.", 3, Unenforceable, ""},
		{"Never read the token!Really", 5, Candidate, "secrets.read"},
		{"No signal in .environment or env", 0, Memory, ""},
		{"Never ` ` touch things", 3, Unenforceable, ""},
		{"Never change the plan?", 3, Unenforceable, ""},
		{"Never change [draft] notes", 3, Unenforceable, ""},
		{"Never make assumptions", 3, Unenforceable, ""},
	} {
		t.Run(tc.text, func(t *testing.T) {
			r := Classify(tc.text)
			if len(r.Sentences) != 1 || r.Class != tc.class || r.Sentences[0].Score != tc.score || r.Sentences[0].Intent != tc.intent || r.Sentences[0].Class != tc.class {
				t.Errorf("got %+v, want %+v", r, tc)
			}
		})
	}
}

func TestSentenceBoundaries(t *testing.T) {
	r := Classify("  - first? 2. Never judge!\u2003*\tA note.\r\n1.\u00a0Never merge with review.\n\n- \nNever read .env")
	want := []string{"first?", "Never judge!", "A note.", "Never merge with review.", "Never read .env"}
	if len(r.Sentences) != len(want) || r.Class != Mixed || !slices.Equal(r.Suggestions, []int{3, 4}) {
		t.Fatalf("%+v", r)
	}
	for i, s := range r.Sentences {
		if s.Text != want[i] {
			t.Errorf("sentence %d: %q, want %q", i, s.Text, want[i])
		}
	}
	if r := Classify("Context.\nMust think carefully."); r.Class != Unenforceable {
		t.Fatalf("%+v", r)
	}
}

func FuzzClassify(f *testing.F) {
	for _, seed := range []string{"", "1. Never print .env.\nAsk before destructive changes!", "... ??!!\r\n- ", "Always think first", "*.go", "a\xffb"} {
		f.Add(seed)
	}
	f.Fuzz(func(t *testing.T, text string) {
		got := Classify(text)
		if !reflect.DeepEqual(got, Classify(text)) {
			t.Fatal("unstable result")
		}
		var candidates []int
		weights := map[string]int{"S1": 3, "S2": 2, "S3": 2, "S4": 1, "N1": -3, "N2": -2, "N3": -2}
		for i, s := range got.Sentences {
			score := 0
			for n, id := range s.Signals {
				if weights[id] == 0 || slices.Contains(s.Signals[:n], id) {
					t.Fatalf("invalid signals: %v", s.Signals)
				}
				score += weights[id]
			}
			if s.Score != score || s.Text == "" {
				t.Fatalf("invalid sentence: %+v", s)
			}
			if s.Class == Candidate {
				if score < 5 || !slices.Contains(s.Signals, "S1") || (!slices.Contains(s.Signals, "S3") && s.Intent == "") {
					t.Fatalf("bad candidate: %+v", s)
				}
				candidates = append(candidates, i)
			}
		}
		if !slices.Equal(candidates, got.Suggestions) {
			t.Fatal("bad suggestion positions")
		}
	})
}
