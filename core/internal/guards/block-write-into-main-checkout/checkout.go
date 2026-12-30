package maincheckout

import (
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

func (g *guard) local(p string) string {
	if strings.HasPrefix(p, "/") {
		return p
	}
	return g.dir + "/" + p
}

func (g *guard) isDir(p string) bool {
	st, err := os.Stat(g.local(p))
	return p != "" && err == nil && st.IsDir()
}

func (g *guard) isFile(p string) bool {
	st, err := os.Stat(g.local(p))
	return p != "" && err == nil && st.Mode().IsRegular()
}

func (g *guard) exists(p string) bool {
	_, err := os.Stat(g.local(p))
	return p != "" && err == nil
}

func (g *guard) isLink(p string) bool {
	st, err := os.Lstat(g.local(p))
	return p != "" && err == nil && st.Mode()&fs.ModeSymlink != 0
}

func (g *guard) searchable(p string) bool {
	const executeOK = 1
	return g.isDir(p) && syscall.Access(g.local(p), executeOK) == nil
}

// byName is p with each ".." taking away the name before it, which has to be a
// folder, as bash's cd reads it first; it is empty where that is not so.
func (g *guard) byName(p string) string {
	var kept []string
	for _, part := range strings.Split(g.local(p), "/") {
		switch part {
		case "", ".":
		case "..":
			if len(kept) == 0 {
				continue
			}
			if !g.isDir("/" + strings.Join(kept, "/")) {
				return ""
			}
			kept = kept[:len(kept)-1]
		default:
			kept = append(kept, part)
		}
	}
	return "/" + strings.Join(kept, "/")
}

// enter is where bash's "cd p && pwd -P" ends: cd takes p by name, and gives it
// to the system as it stands when that names no folder to enter.
func (g *guard) enter(p string) (string, bool) {
	for _, try := range []string{g.byName(p), g.local(p)} {
		if g.searchable(try) {
			if real, err := filepath.EvalSymlinks(try); err == nil {
				return real, true
			}
		}
	}
	return "", false
}

func (g *guard) enterPhysical(p string) (string, bool) {
	if !g.searchable(p) {
		return "", false
	}
	real, err := filepath.EvalSymlinks(g.local(p))
	return real, err == nil
}

func (g *guard) driveRoot(p string) bool {
	return g.letter(g.ch(p, 0)) && oneOf(p[len(g.ch(p, 0)):], ":", ":/", `:\`)
}

func trimSlashes(p string) string { return strings.TrimRight(p, "/") }

func baseName(p string) string {
	if y := trimSlashes(p); y != "" {
		return base(y)
	}
	return "/"
}

func dirName(p string) string {
	y := trimSlashes(p)
	if y == "" {
		return "/"
	}
	i := strings.LastIndexByte(y, '/')
	if i < 0 {
		return "."
	}
	if y = trimSlashes(y[:i]); y == "" {
		return "/"
	}
	return y
}

func collapse(root, tail string) string {
	for tail != "" {
		var part string
		part, tail, _ = strings.Cut(tail, "/")
		switch part {
		case "", ".":
		case "..":
			if root != "/" {
				if root = shortDir(root); root == "" {
					root = "/"
				}
			}
		default:
			if root == "/" {
				root += part
			} else {
				root += "/" + part
			}
		}
	}
	return root
}

func (g *guard) resolvePrefix(p, tail string) (string, bool) {
	if p == "" {
		return "", false
	}
	for prev := ""; !g.isDir(p) && p != prev && p != "/" && !g.driveRoot(p); {
		tail = baseName(p) + "/" + tail
		prev = p
		p = dirName(p)
	}
	real := p
	if !g.driveRoot(p) || g.isDir(p) {
		var ok bool
		if real, ok = g.enter(p); !ok {
			return "", false
		}
	}
	return chomp(collapse(real, tail)), true
}

func (g *guard) canon(p string, followLast bool) (string, bool) {
	if p == "" {
		return "", false
	}
	if !g.absolute(p) {
		p = g.pwd + "/" + p
	}
	tail := ""
	if !followLast && g.isLink(p) {
		tail = chomp(baseName(p)) + "/"
		p = chomp(dirName(p))
	}
	real, ok := g.resolvePrefix(p, tail)
	if !ok {
		return "", false
	}
	if followLast {
		const maxHops = 40
		hops := 0
		for ; hops < maxHops && g.isLink(real); hops++ {
			target, err := os.Readlink(g.local(real))
			if target = chomp(target); err != nil || target == "" {
				break
			}
			if g.absolute(target) {
				real = target
			} else {
				dir := shortDir(real)
				if dir == "" {
					dir = "/"
				}
				real = collapse(dir, target)
			}
			if r, ok := g.resolvePrefix(real, ""); ok && r != "" {
				real = r
			}
		}
		if hops >= maxHops && g.isLink(real) {
			return "", false
		}
	}
	return chomp(real), true
}

func (g *guard) repoRoot(p string) (string, bool) {
	if p == "" {
		return "", false
	}
	d := p
	if !g.isDir(p) {
		d = dirName(p)
	}
	for prev := ""; d != prev; {
		if g.exists(d + "/.git") {
			return strings.TrimSuffix(d, "/"), true
		}
		prev = d
		d = dirName(d)
	}
	return "", false
}

func (g *guard) run(env []string, name string, args ...string) (string, int) {
	path := g.lookPath(name)
	if path == "" {
		return "", 127
	}
	c := exec.Command(path, args...)
	c.Dir = g.dir
	c.Env = env
	start := g.output
	if start == nil {
		start = (*exec.Cmd).Output
	}
	out, err := start(c)
	var exit *exec.ExitError
	switch {
	case err == nil:
		return chomp(string(out)), 0
	case errors.As(err, &exit) && exit.ExitCode() >= 0:
		return chomp(string(out)), exit.ExitCode()
	}
	return chomp(string(out)), 126
}

func (g *guard) git(dir string, args ...string) (string, int) {
	return g.run(g.env, "git", append([]string{"-C", dir}, args...)...)
}

func (g *guard) cleanGit(dir string, names []string, args ...string) (string, int) {
	env := make([]string, 0, len(g.env))
	for _, e := range g.env {
		if !oneOf(before(e, "="), names...) {
			env = append(env, e)
		}
	}
	return g.run(env, "git", append([]string{"-C", dir}, args...)...)
}

// shellPath is what the Mac's bash searches when PATH is not set.
const shellPath = "/usr/gnu/bin:/usr/local/bin:/bin:/usr/bin:."

func (g *guard) lookPath(name string) string {
	path, ok := g.lookupEnv("PATH")
	if !ok {
		path = shellPath
	}
	for _, d := range strings.Split(path, ":") {
		if d == "" {
			d = "."
		}
		p := g.local(d + "/" + name)
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() && syscall.Access(p, 1) == nil {
			return p
		}
	}
	return ""
}

type branch struct {
	name string
	code int
}

func (g *guard) branchOf(dir string) branch {
	if b, ok := g.branches[dir]; ok {
		return b
	}
	b := branch{code: 2}
	if gitDir, rc := g.git(dir, "rev-parse", "--absolute-git-dir"); rc == 0 && g.isFile(gitDir+"/HEAD") {
		if head, err := os.ReadFile(g.local(gitDir + "/HEAD")); err == nil {
			ref, ok := strings.CutPrefix(chomp(string(head)), "ref: refs/heads/")
			b = branch{code: 1}
			if ok {
				b = branch{name: ref}
			}
		}
	}
	g.branches[dir] = b
	return b
}

func (g *guard) onMain(dir string) int {
	b := g.branchOf(dir)
	switch {
	case b.code == 2:
		return 2
	case b.name == "main" || b.name == "master":
		return 0
	}
	return 1
}

func (g *guard) primaryRoot(d string) (string, bool) {
	if bare, rc := g.git(d, "rev-parse", "--is-bare-repository"); rc != 0 || bare != "false" {
		return "", false
	}
	gitDir, rc := g.git(d, "rev-parse", "--absolute-git-dir")
	if rc != 0 {
		return "", false
	}
	gitDir, ok := g.enterLogical(gitDir)
	if !ok {
		return "", false
	}
	common, rc := g.git(d, "rev-parse", "--git-common-dir")
	if rc != 0 || !g.searchable(d) {
		return "", false
	}
	if !strings.HasPrefix(common, "/") {
		common = d + "/" + common
	}
	if common, ok = g.enterLogical(common); !ok {
		return "", false
	}
	if gitDir != common {
		return dirName(common), true
	}
	top, rc := g.git(d, "rev-parse", "--show-toplevel")
	return top, rc == 0
}

// enterLogical is where bash's "cd p && pwd" ends.
func (g *guard) enterLogical(p string) (string, bool) {
	if named := g.byName(p); g.searchable(named) {
		return named, true
	}
	return g.enterPhysical(p)
}

func (g *guard) secretName(p string) bool {
	p = strings.TrimPrefix(strings.TrimPrefix(p, `"`), "'")
	p = strings.TrimSuffix(strings.TrimSuffix(p, `"`), "'")
	b := base(p)
	b = lowerASCII(b[strings.LastIndexByte(b, '\\')+1:])
	b = strings.TrimRight(b, " .")
	if secretNoSet.has(b) {
		return false
	}
	key, ok := strings.CutPrefix(b, "key-")
	if ok && strings.HasSuffix(key, ".env") && g.letter(g.ch(key, 0)) && key[len(g.ch(key, 0)):] == ".env" {
		return true
	}
	return secretSet.has(b)
}

type verdict struct {
	root string
	code int
}

func (g *guard) verdictOf(file string) verdict {
	v, ok := g.verdicts[file]
	if !ok {
		v = g.judge(file)
		g.verdicts[file] = v
	}
	return v
}

func (g *guard) judge(file string) verdict {
	root, ok := g.repoRoot(file)
	root = strings.TrimSuffix(root, "/")
	if !ok || root == "" {
		return verdict{}
	}
	open := verdict{root: root}
	if strings.HasPrefix(file, root+"/handovers/") || g.scratchClone(root) {
		return open
	}
	code := 1
	switch g.onMain(root) {
	case 1:
		if !g.isDir(root + "/.git") {
			return open
		}
		code = 2
	case 2:
		if g.strayGit(file, root) {
			return open
		}
		return verdict{root, 3}
	}
	if !g.secretName(file) && base(file) != ".single-writer" {
		if _, rc := g.git(root, "ls-files", "--error-unmatch", "--", file); rc == 1 {
			if _, rc = g.git(root, "check-ignore", "-q", "--", file); rc == 0 {
				return open
			}
		}
	}
	if g.getenv("EDIT_ON_MAIN_OK") == "1" || g.isFile(root+"/.single-writer") {
		return open
	}
	return verdict{root, code}
}

var gitPlaceVars = []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE"}

func (g *guard) tempBases() []string {
	var out []string
	for _, b := range []string{g.getenv("TMPDIR"), "/tmp"} {
		if b = strings.TrimSuffix(b, "/"); b != "" {
			if real, ok := g.enterPhysical(b); ok {
				out = append(out, real)
			}
		}
	}
	return out
}

func (g *guard) scratchClone(repo string) bool {
	if !g.isDir(repo+"/.git") || g.isLink(repo+"/.git") || g.exists(repo+"/.git/commondir") {
		return false
	}
	uid := strconv.Itoa(os.Geteuid())
	for _, b := range g.tempBases() {
		rest, ok := strings.CutPrefix(repo, b+"/claude-"+uid+"/")
		if !ok || rest == "" {
			continue
		}
		p := strings.SplitN(rest, "/", 4)
		if len(p) == 4 && p[0] != "" && p[1] != "" && p[2] == "scratchpad" && p[3] != "" {
			return g.scratchCloneChecks(repo)
		}
	}
	home := g.home
	if home == "" {
		home = "/nonexistent"
	}
	real, ok := g.enterPhysical(home)
	if ok && len(repo) > len(real+"/.himmel/scratch/") && strings.HasPrefix(repo, real+"/.himmel/scratch/") {
		return g.scratchCloneChecks(repo)
	}
	return false
}

func (g *guard) scratchCloneChecks(repo string) bool {
	if g.exists(repo + "/.himmel-dev") {
		return false
	}
	if project := g.getenv("CLAUDE_PROJECT_DIR"); project != "" {
		if real, ok := g.enterPhysical(project); ok {
			primary, _ := g.primaryRoot(real)
			if repo == real || repo == primary {
				return false
			}
		}
	}
	if !g.selfContained(repo) {
		return false
	}
	return g.adoptedPrimary(repo) == 1
}

func (g *guard) adoptedPrimary(repo string) int {
	helper := g.scripts + "/../handover/chief-kit/adopted-primary.sh"
	if !g.isFile(helper) {
		return 127
	}
	_, rc := g.run(g.env, "bash", helper, repo)
	return rc
}

func (g *guard) selfContained(repo string) bool {
	out, rc := g.cleanGit(repo, gitPlaceVars, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel")
	got := append(strings.Split(out, "\n"), "", "", "")
	if rc != 0 {
		return false
	}
	for i, want := range []string{repo + "/.git", repo + "/.git", repo} {
		if real, ok := g.enterPhysical(got[i]); got[i] == "" || !ok || real != want {
			return false
		}
	}
	err := filepath.WalkDir(repo+"/.git", func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return fs.ErrInvalid
		}
		if d.Type().IsRegular() {
			info, err := d.Info()
			if err != nil {
				return err
			}
			if st, ok := info.Sys().(*syscall.Stat_t); !ok || st.Nlink > 1 {
				return fs.ErrInvalid
			}
		}
		return nil
	})
	if err != nil {
		return false
	}
	_, rc = g.cleanGit(repo, gitPlaceVars, "config", "--get", "core.worktree")
	return rc == 1
}

func (g *guard) strayGit(file, repo string) bool {
	uid := strconv.Itoa(os.Geteuid())
	pad, padBase := "", ""
	for _, b := range g.tempBases() {
		head := b + "/claude-" + uid + "/"
		rest, ok := strings.CutPrefix(file, head)
		if !ok || rest == "" {
			continue
		}
		p := strings.SplitN(rest, "/", 4)
		if len(p) >= 3 && p[0] != "" && p[1] != "" && p[2] == "scratchpad" {
			pad, padBase = head+p[0]+"/"+p[1]+"/scratchpad", b
			break
		}
	}
	if pad == "" || repo == pad || !strings.HasPrefix(pad+"/", repo+"/") || !strings.HasPrefix(repo+"/", padBase+"/") ||
		!g.isDir(repo+"/.git") || g.isLink(repo+"/.git") {
		return false
	}
	for _, e := range []string{"HEAD", "commondir", "gitdir"} {
		if g.exists(repo+"/.git/"+e) || g.isLink(repo+"/.git/"+e) {
			return false
		}
	}
	if _, rc := g.cleanGit(repo, gitPlaceVars[:3], "rev-parse", "--git-dir"); rc == 0 {
		return false
	}
	parent := shortDir(repo)
	if parent == "" {
		parent = "/"
	}
	_, found := g.repoRoot(parent)
	return !found
}
