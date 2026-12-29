package blockeditlivesettings

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
)

const realpathM = "realpath-m"

func (g *guard) full(p string) string {
	if strings.HasPrefix(p, "/") {
		return p
	}
	return g.input.Dir + "/" + p
}

func (g *guard) exists(p string) bool {
	if p == "" {
		return false
	}
	_, err := os.Stat(g.full(p))
	return err == nil
}

func (g *guard) isLink(p string) bool {
	if p == "" {
		return false
	}
	i, err := os.Lstat(g.full(p))
	return err == nil && i.Mode()&os.ModeSymlink != 0
}

func (g *guard) isDir(p string) bool {
	if p == "" {
		return false
	}
	i, err := os.Stat(g.full(p))
	return err == nil && i.IsDir()
}

func (g *guard) isFile(p string) bool {
	if p == "" {
		return false
	}
	i, err := os.Stat(g.full(p))
	return err == nil && i.Mode().IsRegular()
}

func (g *guard) output(program string, args ...string) (string, bool) {
	path, err := guards.LookPath(g.input, program)
	if err != nil {
		return "", false
	}
	c := exec.Command(path, args...)
	c.Args[0] = program
	c.Dir, c.Env = g.input.Dir, g.input.Env
	out, err := g.input.Run(c)
	if err != nil {
		return "", false
	}
	return chomp(string(out)), true
}

// realpathFillsIn tells whether `realpath -m` works here, without running it:
// the GNU program has the option, the one that ships with macOS has not.
func (g *guard) realpathFillsIn() bool {
	path, err := guards.LookPath(g.input, "realpath")
	if err != nil {
		return false
	}
	if runtime.GOOS != "darwin" {
		return true
	}
	real, err := filepath.EvalSymlinks(path)
	return err == nil && (strings.Contains(real, "/coreutils/") || strings.Contains(real, "/gnubin/"))
}

func (g *guard) driveForm(p string) string {
	p = strings.ReplaceAll(p, `\`, "/")
	if at(p, 0) == '/' {
		if c := g.ch(p, 1); g.letter(c) && at(p, 1+len(c)) == '/' {
			return strings.ToUpper(c) + ":" + p[1+len(c):]
		}
		return p
	}
	if c := g.ch(p, 0); g.lowerLetter(c) && strings.HasPrefix(p[len(c):], ":/") {
		return strings.ToUpper(c) + p[len(c):]
	}
	return p
}

func (g *guard) canon(p string) (string, bool) {
	p = chomp(g.driveForm(p))
	switch g.canonMode {
	case realpathM:
		if g.canonRuns {
			return g.output("realpath", "-m", p)
		}
		if p == "" {
			return "", false
		}
	case "python3", "python":
		if !g.has(g.canonMode) || !utf8.ValidString(p) {
			return "", false
		}
	default:
		return "", false
	}
	if !strings.HasPrefix(p, "/") {
		dir := g.input.Dir
		if real, err := filepath.EvalSymlinks(dir); err == nil {
			dir = real
		}
		p = dir + "/" + p
	}
	out, _ := followLinks("/", p, map[string]*string{})
	return chomp(filepath.Clean(out)), true
}

func followLinks(path, rest string, seen map[string]*string) (string, bool) {
	if strings.HasPrefix(rest, "/") {
		path = "/"
	}
	for rest != "" {
		var part string
		part, rest, _ = strings.Cut(rest, "/")
		switch part {
		case "", ".":
			continue
		case "..":
			path = filepath.Dir(path)
			continue
		}
		next := filepath.Join(path, part)
		info, err := os.Lstat(next)
		if err != nil || info.Mode()&os.ModeSymlink == 0 {
			path = next
			continue
		}
		if known, ok := seen[next]; ok {
			if known == nil {
				return next + "/" + rest, false
			}
			path = *known
			continue
		}
		seen[next] = nil
		link, err := os.Readlink(next)
		if err != nil {
			path = next
			continue
		}
		real, ok := followLinks(path, link, seen)
		if !ok {
			return real + "/" + rest, false
		}
		seen[next] = &real
		path = real
	}
	return path, true
}

type fences struct {
	done                                      bool
	t3Files, t3Dirs, registry, agy, harnesses string
}

func (g *guard) harnessDir() string {
	root := g.scripts + "/../.."
	if g.isFile(root + "/.git") {
		if data, err := os.ReadFile(root + "/.git"); err == nil && len(data) > 0 {
			line := strings.TrimPrefix(before(string(data), "\n"), "gitdir: ")
			line = strings.TrimSuffix(line, "\r")
			if at(line, 0) != '/' && !(g.letter(g.ch(line, 0)) && at(line, len(g.ch(line, 0))) == ':') {
				line = root + "/" + line
			}
			if star("*/.git/worktrees/*", line) {
				return line[:strings.LastIndex(line, "/.git/worktrees/")] + "/scripts/harnesses"
			}
		}
	}
	return root + "/scripts/harnesses"
}

func (g *guard) fencePaths() *fences {
	f := &g.fence
	if f.done {
		return f
	}
	f.done = true
	add := func(list *string, want string) {
		got, ok := g.canon(want)
		got = strings.TrimSuffix(got, "/")
		want = strings.TrimSuffix(want, "/")
		if ok && got != "" && (g.isLink(want) || g.fold(base(got)) == g.fold(base(want))) {
			*list += got + "\n"
		}
	}
	t3 := g.env("T3CODE_HOME")
	for _, h := range []string{g.underHome("/.t3"), t3} {
		if h == "" {
			continue
		}
		add(&f.t3Files, h+"/userdata/settings.json")
		add(&f.t3Dirs, h+"/userdata")
		add(&f.t3Dirs, h)
		add(&f.agy, h+"/userdata/providers/antigravity")
	}
	for _, h := range []string{g.underHome("/.claude"), g.env("CLAUDE_CONFIG_DIR")} {
		if h != "" {
			add(&f.registry, h+"/sessions")
		}
	}
	if g.home != "" {
		add(&f.agy, g.home+"/.gemini/config")
	}
	add(&f.harnesses, g.harnessDir())
	return f
}

func (g *guard) underHome(rest string) string {
	if g.home == "" {
		return ""
	}
	return g.home + rest
}

func (g *guard) fold(s string) string {
	if !g.loc.UTF8 {
		return lowerASCII(s)
	}
	return strings.ToLower(s)
}

func (g *guard) isOn(list, path string) bool    { return g.fenceMatch(list, path, false) }
func (g *guard) isUnder(list, path string) bool { return g.fenceMatch(list, path, true) }

func (g *guard) fenceMatch(list, path string, under bool) bool {
	path = g.fold(path)
	for _, line := range strings.Split(g.fold(list), "\n") {
		if line != "" && (path == line || under && strings.HasPrefix(path, line+"/")) {
			return true
		}
	}
	return false
}

func (g *guard) textNames(list, text string, under bool) bool {
	text = g.fold(text)
	ends := func(c string) bool { return g.isSpace(c) || strings.Contains(";&|)<>", c) }
	for _, line := range strings.Split(g.fold(list), "\n") {
		if line == "" {
			continue
		}
		for _, end := range []string{"", "/", "/."} {
			if strings.HasSuffix(text, line+end) || g.followed(text, line+end, ends) {
				return true
			}
		}
		if under && strings.Contains(text, line+"/") {
			return true
		}
	}
	return false
}

type gitDirs struct{ dir, common string }

type gitMemory struct {
	dirs map[string]gitDirs
	mine *string
}

func (g *guard) commonDir(dir string) (string, bool) {
	return g.output("git", "-C", dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
}

func (g *guard) ownRepo() string {
	if g.git.mine == nil {
		mine, ok := g.commonDir(g.scripts)
		if ok {
			mine, ok = g.canon(mine)
		}
		if !ok {
			mine = ""
		}
		g.git.mine = &mine
	}
	return *g.git.mine
}

func (g *guard) foreign() bool { return g.env("HIMMEL_ANTIGRAVITY_FOREIGN") == "1" }

func (g *guard) foreignRepo(common string) bool {
	return g.foreign() && g.ownRepo() != "" && common != g.ownRepo()
}

func (g *guard) anchor(dir string) string {
	for prev := ""; dir != prev; {
		if g.exists(dir + "/.git") {
			return dir
		}
		prev = dir
		dir = dirname(dir)
	}
	return ""
}

func (g *guard) repoDirs(anchor string) gitDirs {
	if d, ok := g.git.dirs[anchor]; ok {
		return d
	}
	var d gitDirs
	if out, ok := g.output("git", "-C", anchor, "rev-parse", "--git-dir", "--git-common-dir"); ok {
		dir, common, two := strings.Cut(out, "\n")
		if strings.Contains(common, "\n") {
			dir, _ = g.output("git", "-C", anchor, "rev-parse", "--git-dir")
			common, _ = g.output("git", "-C", anchor, "rev-parse", "--git-common-dir")
		}
		if two && dir != "" && common != "" {
			d.dir = g.canonFrom(anchor, dir)
			d.common = g.canonFrom(anchor, common)
		}
	}
	if g.git.dirs == nil {
		g.git.dirs = map[string]gitDirs{}
	}
	g.git.dirs[anchor] = d
	return d
}

func (g *guard) canonFrom(anchor, p string) string {
	if !g.absolute(p) {
		p = anchor + "/" + p
	}
	real, ok := g.canon(p)
	if !ok {
		return ""
	}
	return real
}

type repository struct {
	isPrimary                         bool
	primaryRoot, ownRoot, homeRootDir string
}

func (g *guard) plainLower(s string) string { return drop(g.lower(s), `"'`) }

func (g *guard) resolveRepo() {
	r := &g.repo
	*r = repository{}
	if anchor := g.anchor(g.cwd); anchor != "" {
		if d := g.repoDirs(anchor); d.dir != "" && d.common != "" {
			r.isPrimary = d.dir == d.common
			r.primaryRoot = g.plainLower(dirname(d.common))
			if own, ok := g.canon(anchor); ok {
				r.ownRoot = g.plainLower(own)
			}
		}
	}
	if g.home != "" {
		if home, ok := g.canon(g.home); ok && home != "" {
			r.homeRootDir = g.plainLower(strings.TrimSuffix(home, "/"))
		}
	}
	g.foreignFolder()
}

func (g *guard) foreignFolder() {
	if !g.foreign() || g.home == "" {
		return
	}
	here, ok := g.canon(g.cwd)
	home, okHome := g.canon(g.home)
	if !ok || !okHome || here == "" || home == "" {
		return
	}
	if strings.HasPrefix(home+"/", strings.TrimSuffix(here, "/")+"/") {
		return
	}
	for _, d := range []string{"/.claude/", "/.t3/", "/.gemini/", "/.agents/"} {
		if strings.HasPrefix(here+"/", home+d) {
			return
		}
	}
	if own := g.cwd + "/.claude"; g.exists(own) || g.isLink(own) {
		if dir, ok := g.canon(own); !ok || dir != here+"/.claude" {
			return
		}
	}
	common, ok := g.commonDir(g.cwd)
	if !ok {
		return
	}
	if common, ok = g.canon(common); !ok || !g.foreignRepo(common) {
		return
	}
	g.repo.isPrimary = false
	g.repo.primaryRoot = g.plainLower(dirname(g.ownRepo()))
	g.repo.ownRoot = g.plainLower(here)
}

type verdictKind int

const (
	allowed verdictKind = iota
	unknown
	deniedRegistry
	deniedAgy
	deniedT3
	deniedHarness
	deniedLive
)

type verdict struct {
	kind verdictKind
	text string
}

func (g *guard) checkTarget(raw string) verdict {
	t := raw
	if !g.absolute(t) {
		t = g.cwd + "/" + t
	}
	real, ok := g.canon(t)
	if !ok || real == "" {
		return verdict{kind: unknown}
	}
	f := g.fencePaths()
	if g.isUnder(f.registry, real) {
		return verdict{kind: deniedRegistry}
	}
	if g.isUnder(f.agy, real) && !g.agyArtifact(real) && !g.inOwnWorktree(real, t) {
		return verdict{kind: deniedAgy}
	}
	if g.isUnder(f.harnesses, real) {
		return verdict{kind: deniedHarness}
	}
	agents := false
	switch g.lower(basename(real)) {
	case "settings.json", "settings.local.json":
	case "hooks.json", "skills.json":
		agents = true
	default:
		return verdict{}
	}
	if !agents && g.isOn(f.t3Files, real) {
		return verdict{kind: deniedT3}
	}
	parent := dirname(real)
	want := ".claude"
	if agents {
		want = ".agents"
	}
	if g.lower(basename(parent)) != want {
		return verdict{}
	}
	if g.home != "" {
		if home, ok := g.canon(g.home); ok && home != "" && g.lower(parent) == g.lower(strings.TrimSuffix(home, "/"))+"/.claude" {
			return verdict{deniedLive, "user-scope live config ($HOME/.claude): " + real}
		}
	}
	if anchor := g.anchor(parent); anchor != "" {
		if d := g.repoDirs(anchor); d.dir != "" && d.dir == d.common && !g.foreignRepo(d.common) {
			return verdict{deniedLive, "primary checkout (git-dir == git-common-dir): " + real}
		}
	}
	return verdict{}
}

func (g *guard) checkFolderTarget(raw string) verdict {
	t := raw
	if !g.absolute(t) {
		t = g.cwd + "/" + t
	}
	real, ok := g.canon(t)
	if !ok || real == "" {
		return verdict{kind: unknown}
	}
	if g.isOn(g.fencePaths().t3Dirs, real) {
		return verdict{kind: deniedT3}
	}
	if lowerASCII(base(real)) == ".claude" {
		return g.checkTarget(real + "/settings.json")
	}
	return g.checkTarget(raw)
}

func (g *guard) lexResolve(from, p string) string {
	if !g.absolute(p) {
		p = from + "/" + p
	}
	var parts []string
	for _, part := range strings.Split(p, "/") {
		switch part {
		case "", ".":
		case "..":
			if len(parts) > 0 {
				parts = parts[:len(parts)-1]
			}
		default:
			parts = append(parts, part)
		}
	}
	return chomp("/" + strings.Join(parts, "/"))
}

func (g *guard) expandHome(p string) string {
	switch p {
	case "$HOME", "${HOME}", "~":
		return g.home
	}
	for _, lead := range []string{"$HOME/", "${HOME}/", "~/"} {
		if rest, ok := strings.CutPrefix(p, lead); ok {
			return g.home + "/" + rest
		}
	}
	return p
}
