package scripttest

import (
	"encoding/binary"
	"errors"
	"fmt"
	"math/rand/v2"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"himmel/core/internal/guards"
)

var glue = []string{" ", " ", " ", " ", "", "  ", "\t", "\n", "; ", " && ", " | ", " \\\n", "'", "\"", " $(", ") ", "`", "=", "/", "${x}", "$'\\x2d", "' ", " << 'E'\n", "\nE\n", " é", "\u00a0"}

func vocabulary(cases []Case) []string {
	seen := map[string]bool{}
	for _, c := range cases {
		if c.Command == nil || len(*c.Command) > 2000 {
			continue
		}
		for _, w := range strings.FieldsFunc(*c.Command, func(r rune) bool { return r == ' ' || r == '\n' }) {
			seen[w] = true
		}
	}
	out := make([]string, 0, len(seen))
	for w := range seen {
		out = append(out, w)
	}
	slices.Sort(out)
	return out
}

func compose(words []string, base string, data []byte) string {
	var b strings.Builder
	b.WriteString(base)
	for len(data) >= 3 {
		b.WriteString(glue[int(data[0])%len(glue)])
		b.WriteString(words[int(binary.BigEndian.Uint16(data[1:]))%len(words)])
		data = data[3:]
	}
	return b.String()
}

func (w *World) same(tb testing.TB, c Case) {
	tb.Helper()
	script := w.Shell(tb, c, defaultWait)
	if script.Silent {
		return
	}
	if got := w.Go(c); got != script && !handed(c, got) {
		tb.Errorf("%s: answers differ\n input  %s\n script %+v\n go     %+v", c.Name, c.Payload(), script, got)
	}
}

func Fuzz(f *testing.F, s Suite, tools ...string) {
	f.Helper()
	cases := Load(f, s.Data+"/cases.jsonl")
	words := vocabulary(cases)
	w := NewWorld(f, s)
	for i, c := range cases {
		if c.Command != nil && len(*c.Command) < 200 && i%100 == 0 {
			f.Add(*c.Command, []byte{0, byte(i), byte(i >> 8)}, byte(i))
		}
	}
	f.Fuzz(func(t *testing.T, base string, data []byte, tool byte) {
		if len(base) > 400 || len(data) > 24 || strings.Contains(base, "\x00") {
			t.Skip()
		}
		text := compose(words, base, data)
		w.same(t, Case{Name: "fuzz", Tool: tools[int(tool)%len(tools)], Command: &text})
	})
}

func Random(t *testing.T, s Suite, count int, seed uint64, tools ...string) {
	t.Helper()
	made := Mix(Load(t, s.Data+"/cases.jsonl"), count, seed, tools...)
	w := NewWorld(t, s)
	forEach(made, func(i int) { w.same(t, made[i]) })
}

// Mix makes count commands out of the words and pieces of the given ones.
func Mix(cases []Case, count int, seed uint64, tools ...string) []Case {
	words := vocabulary(cases)
	short := slices.DeleteFunc(slices.Clone(cases), func(c Case) bool { return c.Command == nil || len(*c.Command) > 300 })
	random := rand.New(rand.NewPCG(seed, 1))
	made := make([]Case, count)
	for i := range made {
		c := short[random.IntN(len(short))]
		text := *c.Command
		data := make([]byte, 3*random.IntN(5))
		for j := range data {
			data[j] = byte(random.IntN(256))
		}
		if random.IntN(2) == 0 && text != "" {
			runes := []rune(text)
			cut := random.IntN(len(runes))
			text = string(runes[:cut]) + glue[random.IntN(len(glue))] + string(runes[min(len(runes), cut+random.IntN(3)):])
		}
		text = compose(words, text, data)
		if random.IntN(3) == 0 {
			text = words[random.IntN(len(words))] + glue[random.IntN(len(glue))] + text
		}
		c.Name, c.Tool, c.Command = fmt.Sprintf("random-%d-%d", seed, i), tools[random.IntN(len(tools))], &text
		made[i] = c
	}
	return made
}

// AnsweredAlike compares every case with the script, for a check that leaves
// some calls to it. It returns how many Go answered and how many it refused.
func AnsweredAlike(t *testing.T, s Suite, cases []Case) (answered, refused int) {
	t.Helper()
	w := NewWorld(t, s)
	var answers, refusals atomic.Int64
	forEach(cases, func(i int) {
		c := cases[i]
		got, err := w.ask(c)
		if errors.Is(err, guards.ErrNoAnswer) {
			return
		}
		if err != nil {
			t.Errorf("%s: a fault in Go: %v\n input  %s", c.Name, err, c.Payload())
		}
		answers.Add(1)
		script := w.Shell(t, c, time.Minute)
		if got != script {
			t.Errorf("%s: answers differ\n input  %s\n env    %v\n script %+v\n go     %+v", c.Name, c.Payload(), c.Env, script, got)
		}
		if script.Refuse {
			refusals.Add(1)
		}
	})
	return int(answers.Load()), int(refusals.Load())
}
