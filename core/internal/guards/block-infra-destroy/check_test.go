package infradestroy

import (
	"errors"
	"path/filepath"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-infra-destroy.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	w := scripttest.NewWorld(t, s)
	refused := 0
	for _, text := range []string{
		"ls -la",
		"git status && echo ok",
		"terraform destroy",
		"cd x && terraform plan",
		"terraform apply -auto-approve -destroy",
		"sudo kubectl -n a delete pod x",
		"env A=1 helm uninstall r",
		"npx prisma migrate reset",
		"npm run build",
		`npx -c "terraform destroy"`,
		`bash -c "dropdb app"`,
		`psql -c "DROP TABLE users"`,
		`psql -c "select 1"`,
		"redis-cli flushall",
		"echo terraform destroy",
		"aws s3 rm s3://b --recursive",
		"aws s3 rm s3://b/k",
		"docker compose down -v",
		"$TF destroy",
		"a=1; $a plan",
		"xargs kubectl delete < f",
		"command -v dropdb",
		`echo "x`,
		`bash -c "x" "`,
		"cat <<EOF\ndropdb x\nEOF",
		"psql <<EOF\ndelete from t;\nEOF",
		"/usr/bin/Terraform.EXE destroy",
	} {
		c := scripttest.Case{Tool: "Bash", Command: &text}
		handed := false
		s.Check = func(in guards.Input) (guards.Decision, error) {
			d, err := Check(in)
			handed = errors.Is(err, guards.ErrNoAnswer)
			return d, err
		}
		got := scripttest.NewWorld(t, s).Go(c)
		if handed {
			continue
		}
		want := w.Shell(t, c, time.Minute)
		if want != got {
			t.Errorf("%q: answers differ\n script %+v\n go     %+v", text, want, got)
		}
		if want.Refuse {
			refused++
		}
	}
	if refused == 0 {
		t.Error("no case was refused")
	}
}

// The script reads more than Go does here, so Go must give no answer.
func TestNoAnswerWhereTheScriptReadsMore(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/block-infra-destroy.sh")
	if err != nil {
		t.Fatal(err)
	}
	var got error
	s := scripttest.Suite{Script: script, Data: "testdata", Check: func(in guards.Input) (guards.Decision, error) {
		d, err := Check(in)
		got = err
		return d, err
	}}
	w := scripttest.NewWorld(t, s)
	wrapped := "bash -c 'cat <''<EOF\n$(dropdb x)\nEOF'"
	plain, read := "ls", "Read"
	for name, c := range map[string]scripttest.Case{
		"a substitution in a wrapped heredoc": {Tool: "Bash", Command: &wrapped},
		"no jq":                               {Tool: "Bash", Command: &plain, Env: map[string]string{"PATH": "/nowhere"}},
		"no jq, another tool":                 {Tool: read, Command: &plain, Env: map[string]string{"PATH": "/nowhere"}},
	} {
		got = nil
		if answer := w.Go(c); !errors.Is(got, guards.ErrNoAnswer) {
			t.Errorf("%s: Go answered %+v, err %v", name, answer, got)
		}
	}
}

func TestNoAnswerForSpecialBlanks(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/block-infra-destroy.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	handed := false
	s.Check = func(in guards.Input) (guards.Decision, error) {
		d, err := Check(in)
		handed = errors.Is(err, guards.ErrNoAnswer)
		return d, err
	}
	w := scripttest.NewWorld(t, s)
	for _, tool := range []string{"Bash", "PowerShell"} {
		for _, blank := range []string{" ", "\v", "\f", "\u0085", "\u00a0", "\u1680", "\u2000", "\u2003", "\u2007", "\u200a", "\u2028", "\u2029", "\u202f", "\u205f", "\u3000"} {
			text := "ls" + blank + "x"
			w.Go(scripttest.Case{Tool: tool, Command: &text})
			if handed != (blank != " ") {
				t.Errorf("%s %q: handed to the script = %v", tool, text, handed)
			}
		}
	}
}
