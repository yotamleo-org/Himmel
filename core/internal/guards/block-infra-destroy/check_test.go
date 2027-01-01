package infradestroy

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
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

// The commands of the script's own suite and mixtures of them.
func TestSameAnswerOnTheSuite(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-infra-destroy.sh")
	if err != nil {
		t.Fatal(err)
	}
	var cases []scripttest.Case
	for _, list := range []string{"deny", "allow", "deny-powershell"} {
		raw, err := os.ReadFile(filepath.Dir(script) + "/fixtures/infra-destroy/" + list + ".tsv")
		if err != nil {
			t.Fatal(err)
		}
		for line := range strings.Lines(string(raw)) {
			id, cmd, ok := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
			if !ok {
				continue
			}
			cmd = strings.ReplaceAll(cmd, `\n`, "\n")
			for _, tool := range []string{"Bash", "PowerShell"} {
				cases = append(cases, scripttest.Case{Name: list + " " + id + " " + tool, Tool: tool, Command: &cmd})
			}
		}
	}
	for i, cmd := range []string{
		"rtk terraform destroy",
		"rtk proxy dropdb app",
		"rtk run -c 'terraform destroy'",
		"/usr/bin/rtk ls && helm uninstall r",
		`bash -c $'r\x74k terraform destroy'`,
		"ssh host terraform destroy",
		"find . -name x -exec dropdb {} \\;",
		"fd -x kubectl delete pod",
		"flock /x -c 'dropdb app'",
		"watch -n 1 terraform destroy",
		"parallel helm uninstall ::: a b",
		"git -c alias.x='!dropdb app' x",
		"git submodule foreach 'terraform destroy'",
		"systemd-run --uid=0 dropdb app",
		"su -c 'dropdb app'",
		"script -c 'dropdb app' /dev/null",
		"tar --checkpoint-action=exec='dropdb app' -cf x y",
		"rsync -e 'dropdb app' a b",
		"ssh -o ProxyCommand='dropdb app' host",
		"xargs kubectl delete pod < f",
	} {
		for _, tool := range []string{"Bash", "PowerShell"} {
			cases = append(cases, scripttest.Case{Name: fmt.Sprintf("started-%d %s", i, tool), Tool: tool, Command: &cmd})
		}
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	whole := len(cases)
	cases = append(cases, scripttest.Mix(cases, 400, 11625, "Bash", "Bash", "PowerShell")...)
	answered, refused := scripttest.AnsweredAlike(t, s, cases)
	t.Logf("%d cases, %d of them mixed: %d answered in Go, %d refused", len(cases), len(cases)-whole, answered, refused)
	if answered < len(cases)/2 || refused < 100 {
		t.Errorf("only %d of %d cases were answered in Go and %d refused", answered, len(cases), refused)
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
	reader, hidden := "rtk terraform destroy", `bash -c $'r\x74k terraform destroy'`
	for name, c := range map[string]scripttest.Case{
		"a substitution in a wrapped heredoc": {Tool: "Bash", Command: &wrapped},
		"the reader rtk":                      {Tool: "Bash", Command: &reader},
		"the reader rtk in a shell text":      {Tool: "Bash", Command: &hidden},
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
