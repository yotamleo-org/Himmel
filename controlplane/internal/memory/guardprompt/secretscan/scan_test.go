package secretscan

import (
	"strings"
	"testing"
)

func TestBoundaries(t *testing.T) {
	fixture := "ghp_HIMMELFIXTURE" + strings.Repeat("x", 23)
	for _, text := range []string{fixture, "ghp_" + strings.Repeat("z", 35), "sk-" + strings.Repeat("z", 19),
		"AKIA" + strings.Repeat("Z", 15), "SECRET=" + strings.Repeat("x", 15),
		strings.Repeat("0123456789abcdef", 4), "Never print a dotenv file"} {
		if r := Check(text); r != nil {
			t.Errorf("false positive: %+v", *r)
		}
	}
	for _, kind := range "opusr" {
		if r := Check(fixture + " gh" + string(kind) + "_" + strings.Repeat("x", 36)); r == nil || r.Pattern != "github" {
			t.Errorf("missed gh%c after placeholder", kind)
		}
	}
	if r := Check("ghs" + "_HIMMELFIXTURE_1234567_" + strings.Repeat("ab.c-", 16)); r == nil || r.Pattern != "github" {
		t.Error("missed the long ghs_ token")
	}
	for _, name := range []string{"TOKEN", "key", "db_password", "APP_SECRET", "AccessToken"} {
		if r := Check(name + "=" + strings.Repeat("a", 16)); r == nil || r.Pattern != "assignment" {
			t.Errorf("missed %s", name)
		}
	}
	for _, kind := range []string{"", "EC ", "OPENSSH ", "ENCRYPTED "} {
		if r := Check("-----BEGIN " + kind + "PRIVATE KEY-----"); r == nil || r.Pattern != "private_key" {
			t.Errorf("missed %s key", kind)
		}
	}
}

func TestFixtureConcatenation(t *testing.T) {
	const prefix = "ghp_HIMMELFIXTURE"
	token := "ghp_" + strings.Repeat("Q9", 18)
	// 20 to 22 filler characters let the first github match eat the real token's head.
	for _, filler := range []int{0, 19, 20, 21, 22, 23} {
		text := prefix + strings.Repeat("Z", filler) + token
		for _, line := range []string{text, prefix + text} {
			if r := Check(line); r == nil || r.Pattern != "github" {
				t.Errorf("missed token glued after %d filler characters", filler)
			}
		}
	}
	mixed := "abcdefghijklmnopqrstuvwxyz0123456789"
	if r := Check(prefix + mixed); r == nil || r.Pattern != "high_entropy" {
		t.Error("missed high-entropy text glued to the fixture prefix")
	}
	fixture := prefix + strings.Repeat("x", 23)
	for _, text := range []string{prefix, fixture, fixture + fixture, fixture + " " + fixture} {
		if r := Check(text); r != nil {
			t.Errorf("false positive: %+v", *r)
		}
	}
}

func TestBrokenPatternTable(t *testing.T) {
	for _, data := range []string{"bad", "[]", strings.Replace(string(patterns), "AKIA", "(", 1)} {
		r := scan("safe", compile([]byte(data)))
		if r == nil || *r != (Refusal{Code: "scanner_failed"}) {
			t.Fatal("broken scanner failed open")
		}
	}
}

func FuzzSecretSuffix(f *testing.F) {
	f.Add("line one\n")
	f.Add("ghp_HIMMELFIXTURE")
	f.Add(strings.Repeat("x", 65537))
	f.Fuzz(func(t *testing.T, prefix string) {
		if Check(prefix+"\nSERVICE_TOKEN="+strings.Repeat("a", 16)) == nil {
			t.Fatal("missed appended secret")
		}
	})
}
