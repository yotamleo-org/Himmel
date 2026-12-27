package prcheck

import (
	"slices"
	"strings"

	"himmel/core/internal/shell"
)

func hasPrefix(s string, prefixes ...string) bool {
	return slices.ContainsFunc(prefixes, func(p string) bool { return strings.HasPrefix(s, p) })
}

func clusterO(w, sub string) bool {
	if len(w) < 2 || w[0] != '-' || w[1] == '-' {
		return false
	}
	valued := "mbBDcFCtsXuSo"
	switch sub {
	case "*", "diff", "log", "show":
		return strings.Contains(w, "O")
	case "grep":
		valued = "efABCm"
	}
	for _, c := range []byte(w[1:]) {
		if c == 'O' {
			return true
		}
		if strings.IndexByte(valued, c) >= 0 {
			break
		}
	}
	return false
}

var (
	listing  = []string{"grep", "log", "show", "diff", "add", "restore", "rm"}
	writing  = []string{"am", "apply", "archive", "bisect", "blame", "branch", "bundle", "checkout", "cherry-pick", "clean", "clone", "commit", "config", "describe", "fetch", "format-patch", "gc", "init", "ls-files", "ls-tree", "merge", "mv", "notes", "pull", "push", "rebase", "reflog", "remote", "reset", "rev-list", "rev-parse", "revert", "shortlog", "stash", "status", "tag", "worktree"}
	runnable = []string{"pager", "alias.", "filter.", "textconv", "fsmonitor", "sshcommand", ".command", "external"}
)

// gitRuns says that the script marks this git call as one that runs a program.
func gitRuns(words []shell.Token, at int) bool {
	sub := ""
	known, dir, paths, next, rebase := false, false, false, false, false
	for j := at + 1; j < len(words) && words[j].Segment == words[at].Segment; j++ {
		t := words[j]
		w := t.Text
		if t.Redirect != "" {
			continue
		}
		if t.Expands || t.Globs {
			if sub == "" {
				sub, dir = "*", false
			}
			if sub == "*" && !known && !paths || next {
				return true
			}
			if rebase && (hasPrefix(w, "-", "{", "$", "*", "?", "[", "~") || strings.Contains(w, "$")) {
				return true
			}
			continue
		}
		if paths {
			continue
		}
		es := sub
		if sub == "" && !known {
			es = "*"
		}
		switch {
		case hasPrefix(w, "--on", "--output-indicator-") || w == "--extended" || w == "--extended-regexp":
		case hasPrefix(w, "--exec", "--upload", "--receive", "ext::", "--ext", "--op", "--ex=", "--exe=", "--ou=", "--out=", "--outp=", "--outpu=", "--output="),
			slices.Contains([]string{"--ex", "--exe", "--ou", "--out", "--outp", "--outpu", "--output"}, w):
			return true
		case hasPrefix(w, "-c", "--config"):
			if sub != "" && !strings.HasPrefix(w, "--") {
				if clusterO(w, es) && sub != "diff" && sub != "log" && sub != "show" {
					return true
				}
				break
			}
			key := w
			switch {
			case w == "-c" || w == "--config-env":
				key = ""
				if j+1 < len(words) {
					key = words[j+1].Text
				}
			case strings.HasPrefix(w, "--config-env="):
				key = w[len("--config-env="):]
			case strings.HasPrefix(w, "-c"):
				key = w[2:]
			}
			key, _, _ = strings.Cut(key, "=")
			if containsAny(strings.ToLower(key), runnable) {
				return true
			}
		case strings.HasPrefix(w, "-"):
			if clusterO(w, es) && sub != "diff" && sub != "log" && sub != "show" {
				return true
			}
		}
		if next {
			next = false
			if w == "run" {
				return true
			}
		}
		if rebase && len(w) > 1 && w[0] == '-' && w[1] != '-' {
			if at := strings.IndexAny(w[1:], "xsXCSr"); at >= 0 && w[1+at] == 'x' {
				return true
			}
		}
		if sub == "*" {
			switch {
			case w == "bisect":
				next = true
			case w == "rebase":
				rebase = true
			case strings.HasPrefix(w, "-"):
			default:
				rebase, next = true, true
			}
		}
		switch {
		case dir:
			dir = false
			if t.Quoted {
				sub = "*"
			}
		case sub == "":
			switch {
			case slices.Contains([]string{"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env", "--attr-source"}, w):
				dir = true
			case hasPrefix(w, "--git-dir=", "--work-tree=", "--namespace=", "--super-prefix=", "--config-env=", "--attr-source=", "-C", "-c"), w == "--no-pager":
			case slices.Contains(listing, w):
				sub = w
			case strings.HasPrefix(w, "-"):
				if !known {
					sub = "*"
				}
			case slices.Contains(writing, w):
				known = true
				next = next || w == "bisect"
				rebase = rebase || w == "rebase"
			default:
				if !known {
					rebase, next, sub = true, true, "*"
				}
			}
			if t.Quoted {
				sub = "*"
			}
		case w == "--":
			paths = true
		}
	}
	return false
}
