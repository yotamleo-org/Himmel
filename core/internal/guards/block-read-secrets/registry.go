package readsecrets

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"
)

const schema = "harness.schema.json"

// loader is the sha256 of the registry.jq that tokenPaths stands for.
const loader = "0fc583e659431e0baae5800a6e5ef855bae095c61586e95599c388f18e88f07b"

var pin = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

type object = map[string]any

func str(v any) bool {
	s, ok := v.(string)
	return ok && s != ""
}

func strs(v any) bool {
	list, ok := v.([]any)
	return ok && !slices.ContainsFunc(list, func(s any) bool { return !str(s) })
}

func optstr(v any) bool {
	_, ok := v.(string)
	return v == nil || ok
}

func every(v any, ok func(any) bool) bool {
	o, is := v.(object)
	if !is {
		return false
	}
	for _, x := range o {
		if !ok(x) {
			return false
		}
	}
	return true
}

func toolEntry(v any) bool {
	o, ok := v.(object)
	if !ok || !str(o["claude"]) {
		return false
	}
	keys, has := o["keys"]
	return !has || every(keys, str)
}

func pluginValue(v any) bool {
	if s, ok := v.(string); ok {
		native, at := strings.CutPrefix(s, "native @ ")
		return s == "himmel copy" || s == "via .claude path" || s == "unavailable" || at && pin.MatchString(native)
	}
	o, ok := v.(object)
	if !ok || len(o) != 3 || o["mode"] != "per-skill" {
		return false
	}
	native, _ := o["native"].(string)
	copies, _ := o["himmel_copy"].([]any)
	return pin.MatchString(native) && len(copies) > 0 && strs(o["himmel_copy"])
}

// shape is registry.jq's test of one descriptor.
func shape(d object) bool {
	for _, k := range []string{"hook_config", "adapter", "deny_dialect", "egress_provider", "lane", "quota_source"} {
		if !optstr(d[k]) {
			return false
		}
	}
	t3, ok1 := d["t3"].(object)
	tools, ok2 := d["tool_map"].(object)
	plugins, ok3 := d["plugins"].(object)
	_, complete := d["complete"].(bool)
	paths, ok4 := d["token_paths"].([]any)
	if !ok1 || !ok2 || !ok3 || !ok4 || !complete || !str(d["id"]) ||
		d["event_map"] != nil && !every(d["event_map"], func(v any) bool { _, ok := v.(string); return ok }) {
		return false
	}
	for _, p := range paths {
		s, _ := p.(string)
		if !strings.HasPrefix(s, "~/") && !strings.HasPrefix(s, "*/") {
			return false
		}
	}
	return str(t3["driver"]) && strs(t3["instance_ids"]) && every(tools["tools"], toolEntry) &&
		optstr(tools["mcp_prefix"]) && len(plugins) > 0 && every(plugins, pluginValue)
}

// tokenPaths gives the login-token globs of the harness registry, and nothing
// for a registry that registry.jq may refuse.
func tokenPaths(dir string) ([]string, bool) {
	jq, err := os.ReadFile(dir + "/registry.jq")
	if sum := sha256.Sum256(jq); err != nil || hex.EncodeToString(sum[:]) != loader {
		return nil, false
	}
	files, err := filepath.Glob(dir + "/*.json")
	if err != nil || strings.ContainsAny(dir, "*?[\\") {
		return nil, false
	}
	var globs, ids, drivers []string
	var listed []any
	for _, f := range files {
		base := filepath.Base(f)
		if strings.HasPrefix(base, ".") {
			continue
		}
		raw, err := os.ReadFile(f)
		var d object
		if err != nil || !utf8.Valid(raw) || json.Unmarshal(raw, &d) != nil || d == nil {
			return nil, false
		}
		if base == schema {
			listed, _ = d["x-listed-harnesses"].([]any)
			continue
		}
		if !shape(d) || d["id"].(string)+".json" != base {
			return nil, false
		}
		ids = append(ids, d["id"].(string))
		drivers = append(drivers, d["t3"].(object)["driver"].(string))
		for _, p := range d["token_paths"].([]any) {
			g := strings.TrimPrefix(p.(string), "~")
			if strings.HasPrefix(g, "/") {
				g = "*" + g
			}
			if strings.ContainsAny(g, "\n\r") {
				return nil, false
			}
			globs = append(globs, strings.ToLower(g))
		}
	}
	if len(listed) == 0 || !strs(listed) || len(globs) == 0 {
		return nil, false
	}
	for _, id := range listed {
		if !slices.Contains(ids, id.(string)) {
			return nil, false
		}
	}
	slices.Sort(drivers)
	return globs, len(slices.Compact(drivers)) == len(ids)
}
