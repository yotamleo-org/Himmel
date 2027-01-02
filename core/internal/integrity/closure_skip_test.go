package integrity

import (
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

// A line that the scan skips wrongly is a sourced file that nobody compares.
func TestSkippedLinesHoldNoSource(t *testing.T) {
	compare := func(name string, raw []byte, file, root string) Closure {
		t.Helper()
		full := scanSources(raw, file, root, isFile, true)
		if got := sourcedClosure(raw, file, root, isFile); !reflect.DeepEqual(got, full) {
			t.Errorf("%s:\n with the skip %+v\n without it   %+v", name, got, full)
		}
		return full
	}

	dir := t.TempDir()
	put(t, filepath.Join(dir, "lib.sh"), "")
	const by = "L=lib.sh\n"
	for _, c := range []struct {
		body  string
		found bool
	}{
		{". lib.sh", true},
		{".\tlib.sh", true},
		{".\vlib.sh", true},
		{".\f \tlib.sh", true},
		{".\u00a0lib.sh", true},
		{".\u2003lib.sh", true},
		{".\u2028lib.sh", true},
		{".\ufefflib.sh", true},
		{"source lib.sh", true},
		{"source\tlib.sh", true},
		{"source\u3000lib.sh", true},
		{"\t . lib.sh", true},
		{"a.b source.x; . lib.sh", true},
		{"echo ./a ...;.\tlib.sh", true},
		{"cd x;. lib.sh", true},
		{"cd x&&. lib.sh", true},
		{"cd x||.\tlib.sh", true},
		{"cd x|source lib.sh", true},
		{"if x;then . lib.sh;fi", true},
		{"if x; then\t.\tlib.sh; fi", true},
		{"else source lib.sh", true},
		{"for x in y;do .\tlib.sh;done", true},
		{"{ .\tlib.sh; }", true},
		{"(.\tlib.sh)", true},
		{"(source lib.sh)", true},
		{"! . lib.sh", true},
		{"echo x . lib.sh", true},
		{"echo ${x#a}; . lib.sh", true},
		{"echo \xff; .\tlib.sh", true},
		{". lib.sh # and more", true},
		{". lib.sh; . none.sh", true},
		{". none.sh", false},
		{"# . lib.sh", false},
		{"\t #. lib.sh", false},
		{"\u00a0# . lib.sh", false},
		{".\u00852 lib.sh", false},
		{"x. lib.sh", false},
		{". \\\nlib.sh", true},
		{".\\\n lib.sh", true},
		{"sou\\\nrce lib.sh", false},
		{". lib.sh \\\n  a b", true},
		{"cd x && \\\n. lib.sh", true},
		{"cd x && \\\n\tsource\tlib.sh", true},
		{".\nlib.sh", false},
		{". lib.sh\r\necho", true},
		{by + ". $L", true},
		{by + "source\t\"${L}\"", true},
		{"\tL=lib.sh\n. $L", true},
		{"cd x;L=lib.sh\n. $L", true},
		{"(L=lib.sh; .\t$L)", true},
		{"{ local\tL=lib.sh; .\t$L; }", true},
		{"export L=lib.sh; . $L", true},
		{"readonly L_2=lib.sh\n. $L_2", true},
		{"[ a = b ] && L=lib.sh\n. $L", true},
		{"a==b; L=lib.sh\n. $L", true},
		{"L=\\\nlib.sh\n. $L", false},
		{"#L=lib.sh\n. $L", false},
		{"L =lib.sh\n. $L", false},
		{"D=\"$(cd \"$(dirname \"$0\")\" && pwd)\"\n.\t\"$D/lib.sh\"", true},
	} {
		if full := compare(c.body, []byte(c.body+"\n"), filepath.Join(dir, "a.sh"), dir); (len(full.Libs) == 1) != c.found {
			t.Errorf("%q: the whole scan finds %v, want a file: %v", c.body, full.Libs, c.found)
		}
	}

	root, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	list, err := exec.Command("git", "-C", root, "ls-files", "-z", "--", "*.sh").Output()
	if err != nil {
		t.Fatal(err)
	}
	var scripts, libs atomic.Int64
	var readers sync.WaitGroup
	names := make(chan string)
	for range runtime.GOMAXPROCS(0) {
		readers.Go(func() {
			for rel := range names {
				path := filepath.Join(root, rel)
				raw, err := os.ReadFile(path)
				if err != nil {
					continue
				}
				scripts.Add(1)
				libs.Add(int64(len(compare(rel, raw, path, root).Libs)))
			}
		})
	}
	for rel := range strings.SplitSeq(strings.TrimSuffix(string(list), "\x00"), "\x00") {
		names <- rel
	}
	close(names)
	readers.Wait()
	t.Logf("%d scripts, %d sourced files", scripts.Load(), libs.Load())
	if scripts.Load() < 100 || libs.Load() < 100 {
		t.Errorf("only %d scripts and %d sourced files", scripts.Load(), libs.Load())
	}
}
