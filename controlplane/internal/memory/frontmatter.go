package memory

import "strings"

// field is one top-level frontmatter entry: a scalar, or a one-level map
// written as an indented block or a {key: value} flow.
type field struct {
	value string
	sub   map[string]string
}

// parseFrontmatter reads the subset of YAML that memory files use. It never
// fails: an unclosed header is prose, and body bytes are preserved.
func parseFrontmatter(raw string) (map[string]field, string) {
	first, rest, _ := strings.Cut(raw, "\n")
	if strings.TrimSuffix(first, "\r") != "---" {
		return nil, raw
	}
	fields := make(map[string]field)
	key, block := "", false
	for rest != "" {
		var line string
		line, rest, _ = strings.Cut(rest, "\n")
		line = strings.TrimSuffix(line, "\r")
		if line == "---" {
			return fields, rest
		}
		text := strings.TrimSpace(line)
		if text == "" || strings.HasPrefix(text, "#") {
			continue
		}
		if line[0] == ' ' || line[0] == '\t' {
			if key == "" {
				continue
			}
			f := fields[key]
			if block {
				f.value = strings.TrimSpace(f.value + " " + text)
			} else if name, value, ok := strings.Cut(text, ":"); ok {
				if f.sub == nil {
					f.sub = make(map[string]string)
				}
				f.sub[name] = unquote(value)
			}
			fields[key] = f
			continue
		}
		name, value, ok := strings.Cut(line, ":")
		if !ok {
			key = ""
			continue
		}
		key, block = strings.TrimSpace(name), false
		value = strings.TrimSpace(value)
		if key == "kind" {
			value, _, _ = strings.Cut(value, " #")
		}
		var f field
		switch {
		case value == "|" || value == "|-" || value == ">" || value == ">-":
			block = true
		case strings.HasPrefix(value, "{") && strings.HasSuffix(value, "}"):
			f.sub = make(map[string]string)
			for pair := range strings.SplitSeq(value[1:len(value)-1], ",") {
				if k, v, ok := strings.Cut(pair, ":"); ok {
					f.sub[strings.TrimSpace(k)] = unquote(v)
				}
			}
		default:
			f.value = unquote(value)
		}
		fields[key] = f
	}
	return nil, raw
}

func unquote(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > 1 && s[0] == s[len(s)-1] && (s[0] == '\'' || s[0] == '"') {
		return s[1 : len(s)-1]
	}
	return s
}
