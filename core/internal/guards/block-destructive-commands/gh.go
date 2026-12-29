package destructive

import (
	"slices"
	"strings"
)

func (c *check) unresolvedGh(s string) {
	r := " " + s + " "
	if unresGh.Match(c.loc, r) {
		deny("gh destructive verb")
	}
	if unresGhMethod.Match(c.loc, r) && unresGhPath.Match(c.loc, r) {
		deny("gh api write on a settings path")
	}
}

func (c *check) gh(ws words, from int) {
	verb, action, args := "", "", 0
scan:
	for j := from; j < len(ws); j++ {
		w := ws[j]
		if w.kind.unresolved() {
			if verb == "api" {
				break
			}
			c.unresolvedGh(ws.join(from))
			return
		}
		switch {
		case w.text == "-r" || w.text == "--repo" || w.text == "--hostname":
			j++
		case strings.HasPrefix(w.text, "-"):
		case args == 0:
			verb, args = w.text, j+1
		default:
			action = w.text
			break scan
		}
	}
	switch {
	case verb == "api":
		c.ghAPI(ws[args:])
	case verb == "pr" && action == "merge":
		for _, w := range ws[args:] {
			if w.text == "--admin" || strings.HasPrefix(w.text, "--admin=") ||
				(w.kind.unresolved() && strings.Contains(w.text, "admin")) {
				deny("gh pr merge --admin")
			}
		}
	case slices.Contains(ghVerbs[verb], action):
		if verb == "variable" && action == "set" && from == 1 && c.ghSwitch(ws[1:]) {
			return
		}
		deny("gh " + verb + " " + action)
	}
}

func (c *check) ghSwitch(args words) bool {
	if strings.ContainsFunc(c.cmd, func(r rune) bool {
		return r > 0x7f || (!isPathByte(byte(r)) && !strings.ContainsRune("/= \t", r))
	}) {
		return false
	}
	for _, w := range strings.Fields(c.cmd) {
		if strings.HasPrefix(w, "-r") {
			return false
		}
		if w != lower(w) && !slices.Contains(c.libs.switchWords, w) {
			return false
		}
	}
	var operands, repos, bodies []string
	for j := 0; j < len(args); j++ {
		w := args[j]
		if w.kind != plainWord {
			return false
		}
		target := &operands
		text := w.text
		switch {
		case text == "-r" || text == "--repo" || text == "-b" || text == "--body":
			target = &bodies
			if strings.HasSuffix(text, "r") || strings.HasSuffix(text, "repo") {
				target = &repos
			}
			if j++; j == len(args) || args[j].kind != plainWord {
				return false
			}
			text = args[j].text
		case strings.HasPrefix(text, "--repo="):
			target, text = &repos, text[len("--repo="):]
		case strings.HasPrefix(text, "--body="):
			target, text = &bodies, text[len("--body="):]
		case strings.HasPrefix(text, "-"):
			return false
		}
		*target = append(*target, text)
	}
	return len(repos) == 1 && len(bodies) == 1 && strings.Join(operands, " ") == "variable set ci_gcp" &&
		(bodies[0] == "on" || bodies[0] == "off") && slices.Contains(c.libs.switchRepos, repos[0])
}

type apiCall struct {
	method   string
	body     bool
	endpoint word
}

func (c *check) apiArguments(args words) apiCall {
	call := apiCall{}
	next := func(j int) string {
		if j < len(args) && args[j].kind == plainWord {
			return args[j].text
		}
		return "unres"
	}
	own := func(w word, text string) string {
		if w.kind != plainWord {
			return "unres"
		}
		return text
	}
	for j := 0; j < len(args); j++ {
		w := args[j]
		switch t := w.text; {
		case t == "-x" || t == "--method":
			j++
			call.method = next(j)
		case strings.HasPrefix(t, "--method="):
			call.method = own(w, t[len("--method="):])
		case strings.HasPrefix(t, "-x"):
			call.method = own(w, t[2:])
		case slices.Contains(apiBodyOptions, t):
			call.body = true
			j++
		case hasAnyPrefix(t, apiBodyValues):
			call.body = true
		case slices.Contains(apiValueOptions, t):
			j++
		case c.shortCluster(t):
			chars := []rune(t[1:])
			for k, r := range chars {
				last := k+1 == len(chars)
				if !strings.ContainsRune("xfhqtp", r) {
					continue
				}
				if last {
					j++
				}
				switch {
				case r == 'f':
					call.body = true
				case r == 'x' && last:
					call.method = next(j)
				case r == 'x':
					call.method = own(w, string(chars[k+1:]))
				}
				break
			}
		case strings.HasPrefix(t, "-"):
		case call.endpoint.text == "":
			call.endpoint = w
		}
	}
	return call
}

func (c *check) shortCluster(t string) bool {
	chars := []rune(t)
	return len(chars) > 2 && chars[0] == '-' && c.loc.IsLower(chars[1])
}

func (c *check) ghAPI(args words) {
	call := c.apiArguments(args)
	m := call.method
	if m == "" && call.body {
		m = "post"
	}
	if !slices.Contains(writeMethods, m) || call.endpoint.text == "" {
		return
	}
	ep := call.endpoint.text
	if scheme, tail, ok := strings.Cut(ep, "://"); ok && scheme != "" && !strings.Contains(scheme, "/") {
		ep = tail
		if _, path, ok := strings.Cut(ep, "/"); ok {
			ep = "/" + path
		}
	}
	ep = strings.TrimPrefix(ep, "/api/v3")
	if call.endpoint.kind != plainWord {
		if strings.HasPrefix(ep, "$") {
			deny("gh api " + m + " on a computed endpoint")
		}
		if call.endpoint.kind == globbed {
			deny("gh api " + m + " on a globbed endpoint")
		}
		filled := c.fillExpansions(ep)
		if filled != ep && computedSubpath(ep) {
			deny("gh api " + m + " on a computed repository subpath")
		}
		ep = filled
	}
	if settingsPath(ep) {
		deny("gh api " + m + " on a repository settings path")
	}
}

func (c *check) fillExpansions(s string) string {
	for n := 0; ; n++ {
		m := expansion.Find(c.loc, s)
		if m == nil {
			return s
		}
		if n >= maxExpansions {
			deny(tooMany)
		}
		s = strings.Replace(s, m[0], "x", 1)
	}
}

func computedSubpath(ep string) bool {
	parts := strings.SplitN(strings.TrimPrefix(strings.TrimPrefix(ep, "/"), "repos/"), "/", 3)
	if len(parts) < 3 {
		return false
	}
	first, _, _ := strings.Cut(parts[2], "/")
	if strings.ContainsAny(first, "$`") {
		return true
	}
	return slices.Contains(settingsRoots, first) && strings.ContainsAny(parts[2], "$`")
}

func matches(pattern, s string) bool {
	parts := strings.Split(pattern, "*")
	rest, ok := strings.CutPrefix(s, parts[0])
	if !ok {
		return false
	}
	if len(parts) == 1 {
		return rest == ""
	}
	for _, p := range parts[1 : len(parts)-1] {
		if _, rest, ok = strings.Cut(rest, p); !ok {
			return false
		}
	}
	return strings.HasSuffix(rest, parts[len(parts)-1])
}

func matchesAny(patterns []string, s string) bool {
	return slices.ContainsFunc(patterns, func(p string) bool { return matches(p, s) })
}

func settingsPath(ep string) bool {
	ep = strings.TrimPrefix(strings.TrimPrefix(ep, "https://api.github.com"), "/")
	ep, _, _ = strings.Cut(ep, "?")
	ep = strings.TrimSuffix(ep, "/")
	if matchesAny(accountPaths, ep) {
		return true
	}
	if !matches("repos/*/*", ep) {
		return false
	}
	_, rest, _ := strings.Cut(strings.TrimPrefix(ep, "repos/"), "/")
	_, sub, _ := strings.Cut(rest, "/")
	return matchesAny(repositoryPaths, sub)
}
