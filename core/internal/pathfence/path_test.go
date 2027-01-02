package pathfence

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func TestResolve(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	check(t, err)
	check(t, os.MkdirAll(base+"/main/a", 0700))
	check(t, os.Mkdir(base+"/work", 0700))
	check(t, os.WriteFile(base+"/main/a/file", nil, 0600))
	for link, target := range map[string]string{
		"work/alias": "../main/a", "work/through": base + "/work/alias/file", "work/dangling": "alias/not/yet",
		"main/a/entry": "file", "work/loop": "loop",
	} {
		check(t, os.Symlink(target, base+"/"+link))
	}
	for i := 1; i <= 41; i++ {
		target := fmt.Sprint(i - 1)
		if i == 1 {
			target = "through"
		}
		check(t, os.Symlink(target, fmt.Sprintf("%s/work/%d", base, i)))
	}
	cwd := base + "/work"
	for _, tc := range []struct {
		path   string
		follow bool
		want   string
	}{
		{"../main/a/../b", true, "main/b"}, {"alias/../b", true, "main/b"}, {"alias//missing/./child", true, "main/a/missing/child"},
		{"through", true, "main/a/file"}, {"through", false, "work/through"}, {"dangling", true, "main/a/not/yet"},
		{"alias", false, "work/alias"}, {"alias/", false, "main/a"}, {"alias/entry", false, "main/a/entry"},
		{"2", true, "main/a/file"}, {"10", true, "main/a/file"}, {"38", true, "main/a/file"},
		{"41", true, ""}, {"loop", true, ""}, {"", true, ""},
	} {
		t.Run(fmt.Sprintf("%s-follow-%t", tc.path, tc.follow), func(t *testing.T) {
			got, err := Resolve(cwd, tc.path, tc.follow)
			if tc.want == "" {
				if err == nil || got != "" {
					t.Fatalf("expected failure, got %q, %v", got, err)
				}
				return
			}
			check(t, err)
			if got != base+"/"+tc.want {
				t.Fatalf("got %q, want %q", got, base+"/"+tc.want)
			}
		})
	}
}

func TestLexicalFence(t *testing.T) {
	for path, want := range map[string]bool{"../main": true, "../main//./a": true, "/main/../work": false, "../main-copy": false, "/../../main/a": true} {
		got, err := Lexical("/work", path)
		check(t, err)
		if Within("/main", got) != want {
			t.Errorf("%q resolved to %q, want within=%t", path, got, want)
		}
	}
	if _, err := Lexical("relative", "child"); err == nil {
		t.Error("accepted a relative base")
	}
}

func TestGitCommonDir(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	check(t, err)
	common := root + "/primary/.git"
	admin := common + "/worktrees/topic"
	wt := root + "/topic"
	check(t, os.MkdirAll(admin, 0700))
	check(t, os.Mkdir(wt, 0700))
	t.Setenv("GIT_COMMON_DIR", wt)
	got, err := GitCommonDir(root + "/primary")
	check(t, err)
	if got != common {
		t.Fatalf("primary: got %q", got)
	}
	for _, target := range []string{"../primary/.git/worktrees/topic", admin} {
		check(t, os.WriteFile(wt+"/.git", []byte("gitdir: "+target+"\n"), 0600))
		for _, ref := range []string{"../..", common} {
			check(t, os.WriteFile(admin+"/commondir", []byte(ref+"\r\n"), 0600))
			got, err = GitCommonDir(wt)
			check(t, err)
			if got != common {
				t.Errorf("gitdir %q commondir %q: got %q", target, ref, got)
			}
		}
	}
	for _, ref := range []string{"", "missing", "../..\nother"} {
		check(t, os.WriteFile(admin+"/commondir", []byte(ref), 0600))
		if _, err := GitCommonDir(wt); err == nil {
			t.Errorf("accepted commondir %q", ref)
		}
	}
	for _, ref := range []string{"bad", "gitdir: ", "gitdir: missing", "gitdir: .git"} {
		check(t, os.WriteFile(wt+"/.git", []byte(ref), 0600))
		if _, err := GitCommonDir(wt); err == nil {
			t.Errorf("accepted gitfile %q", ref)
		}
	}
}

// guard_canon_path names the file the system opens, or fails.
func TestCanonical(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	check(t, err)
	check(t, os.MkdirAll(base+"/main/a", 0700))
	cwd := base + "/work"
	check(t, os.Mkdir(cwd, 0700))
	check(t, os.Symlink("../main/a", cwd+"/alias"))
	check(t, os.Symlink("alias/not/yet", cwd+"/dangling"))
	check(t, os.Symlink("alias/../b", cwd+"/entry"))
	check(t, os.Symlink("missing/../alias/x", cwd+"/later"))
	check(t, os.Symlink("missing/../alias/../b", cwd+"/behind"))
	check(t, os.Symlink("loop", cwd+"/loop"))
	drive, err := Canonical(cwd, "C:/repo/file", true)
	check(t, err)
	if drive != "C:/repo/file" {
		t.Errorf("drive path anchored at cwd: %q", drive)
	}
	shut := ""
	if os.Geteuid() == 0 {
		shut = "work/b"
	}
	check(t, os.Mkdir(cwd+"/shut", 0))
	for _, tc := range []struct {
		path   string
		follow bool
		want   string
	}{
		{"shut/../b", true, shut},
		{"alias/../b", true, "main/b"},
		{"alias/../b", false, "main/b"},
		{"alias/..", true, "main"},
		{"entry", true, "main/b"},
		{"entry", false, "work/entry"},
		{"later", true, "main/a/x"},
		{"missing/../entry", false, "work/entry"},
		{"missing/../alias/../b", true, "main/b"},
		{"missing/./sub/../../alias/..", true, "main"},
		{"behind", true, "main/b"},
		{"missing/..", true, "work"},
		{"missing/../alias/", false, "main/a"},
		{"loop", false, "work/loop"},
		{"loop", true, ""},
		{"loop/x", true, ""},
		{"loop/../x", true, ""},
		{"loop/x", false, ""},
		{"alias/missing/../../b", true, "main/b"},
		{"missing/../alias/file", true, "main/a/file"},
		{"alias", false, "work/alias"},
		{"alias/", false, "main/a"},
		{"dangling", true, "main/a/not/yet"},
		{"dangling", false, "work/dangling"},
	} {
		fn := "guard_canon_path"
		if !tc.follow {
			fn = "guard_canon_path_nofollow"
		}
		oracle := exec.Command("bash", "-c", `source ../../../scripts/guardrails/lib.sh && cd "$1" && "$2" "$3"`, "_", cwd, fn, tc.path)
		live, liveErr := oracle.Output()
		got, err := Canonical(cwd, tc.path, tc.follow)
		if tc.want == "" {
			if err == nil || liveErr == nil || len(live) > 0 {
				t.Errorf("%s follow=%t: got %q and %q, want a failure", tc.path, tc.follow, got, live)
			}
			continue
		}
		check(t, liveErr)
		check(t, err)
		if got != base+"/"+tc.want || string(live) != got+"\n" {
			t.Errorf("%s follow=%t: got %q, want %q", tc.path, tc.follow, got, tc.want)
		}
	}
}
