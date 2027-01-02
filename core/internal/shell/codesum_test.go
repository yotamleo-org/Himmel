package shell

import "testing"

func TestCodeSum(t *testing.T) {
	t.Parallel()
	const script = "#!/usr/bin/env bash\n# what it does\nif [ \"$1\" = a ]; then\n\techo '# no comment' # why\nfi\ncat <<E\n# text\nE\n"
	sum := func(src string) string {
		t.Helper()
		s, err := CodeSum([]byte(src))
		if err != nil {
			t.Fatalf("%q: %v", src, err)
		}
		return s
	}
	want := sum(script)
	for name, src := range map[string]string{
		"another comment":  "#!/usr/bin/env bash\n# other words\n# in two lines\nif [ \"$1\" = a ]; then\n\techo '# no comment'\nfi\ncat <<E\n# text\nE\n",
		"another layout":   "#!/usr/bin/env bash\n\n\nif [ \"$1\" = a ]\nthen\n    echo '# no comment'\nfi\n\ncat <<E\n# text\nE\n",
		"without comments": "if [ \"$1\" = a ]; then\n\techo '# no comment'\nfi\ncat <<E\n# text\nE\n",
	} {
		if sum(src) != want {
			t.Errorf("%s: another sum", name)
		}
	}
	for name, src := range map[string]string{
		"a word in quotes that looks like a comment": "if [ \"$1\" = a ]; then\n\techo '# a comment'\nfi\ncat <<E\n# text\nE\n",
		"a line of a heredoc":                        "if [ \"$1\" = a ]; then\n\techo '# no comment'\nfi\ncat <<E\n# other\nE\n",
		"a command became a comment":                 "if [ \"$1\" = a ]; then\n\techo '# no comment'\nfi\n# cat <<E\n",
		"quotes are gone":                            "if [ $1 = a ]; then\n\techo '# no comment'\nfi\ncat <<E\n# text\nE\n",
		"a quoted heredoc":                           "if [ \"$1\" = a ]; then\n\techo '# no comment'\nfi\ncat <<'E'\n# text\nE\n",
		"another operator":                           "if [ \"$1\" != a ]; then\n\techo '# no comment'\nfi\ncat <<E\n# text\nE\n",
	} {
		if sum(src) == want {
			t.Errorf("%s: the same sum", name)
		}
	}
	if s, err := CodeSum([]byte("if true; then")); err == nil {
		t.Errorf("half a script has the sum %s", s)
	}
}
