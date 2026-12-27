package dispatch

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"reflect"
	"slices"
	"strings"
	"sync"

	"himmel/core/internal/jsvalue"
)

//go:embed harness-tool-map.json
var toolMapRaw []byte

type foreignTool struct {
	Claude string            `json:"claude"`
	Keys   map[string]string `json:"keys"`
	Allow  []string          `json:"allow"`
	Empty  []string          `json:"empty"`
}

type toolMap struct {
	Tools      map[string]foreignTool `json:"tools"`
	MCPServers []string               `json:"mcp_servers"`
	Events     map[string]string      `json:"events"`
}

var foreignTools = sync.OnceValues(func() (toolMap, error) {
	var m toolMap
	err := json.Unmarshal(toolMapRaw, &m)
	return m, err
})

const maxSafeInteger = 1<<53 - 1

// sameTable says whether translating with this program's table answers the call
// as today's runner does with the checkout's. Equal bytes do. With other bytes,
// only a name that neither table translates does: both pass it on unchanged.
func sameTable(payload []byte, checkout func() ([]byte, error)) error {
	var in map[string]any
	if json.Unmarshal(payload, &in) != nil {
		return nil
	}
	name, ok := in["tool_name"].(string)
	if !ok {
		return nil
	}
	raw, err := checkout()
	if err != nil {
		return fmt.Errorf("the checkout's tool table: %w", err)
	}
	if bytes.Equal(raw, toolMapRaw) {
		return nil
	}
	if !usableTable(raw) {
		return errors.New("the checkout's tool table is not one today's runner can use")
	}
	var theirs toolMap
	if err := json.Unmarshal(raw, &theirs); err != nil {
		return fmt.Errorf("the checkout's tool table: %w", err)
	}
	ours, err := foreignTools()
	if err != nil {
		return fmt.Errorf("harness tool table: %w", err)
	}
	server, tool, found := strings.Cut(name, "__")
	for _, m := range []toolMap{ours, theirs} {
		if _, named := m.Tools[name]; named || found && tool != "" && slices.Contains(m.MCPServers, server) {
			return fmt.Errorf("%s: the checkout's tool table differs from this program's", name)
		}
	}
	return nil
}

// usableTable is the form harness-tool-translate.js asks of its table; with any
// other it refuses every call that names a tool.
func usableTable(raw []byte) bool {
	var table struct {
		Tools   map[string]map[string]any `json:"tools"`
		Servers []any                     `json:"mcp_servers"`
		Events  map[string]any            `json:"events"`
	}
	if json.Unmarshal(raw, &table) != nil || table.Tools == nil || table.Servers == nil || table.Events == nil {
		return false
	}
	isString := func(v any) bool { _, ok := v.(string); return ok }
	strs := func(v any) bool {
		list, ok := v.([]any)
		return ok && !slices.ContainsFunc(list, func(e any) bool { return !isString(e) })
	}
	for _, t := range table.Tools {
		if !isString(t["claude"]) || !strs(t["allow"]) {
			return false
		}
		if v, has := t["empty"]; has && !strs(v) {
			return false
		}
		if v, has := t["keys"]; has {
			keys, ok := v.(map[string]any)
			if !ok {
				return false
			}
			for _, to := range keys {
				if !isString(to) {
					return false
				}
			}
		}
	}
	for _, e := range table.Events {
		if !isString(e) {
			return false
		}
	}
	return strs(table.Servers)
}

func (h *Harness) translate(raw []byte) ([]byte, error) {
	var in map[string]any
	if json.Unmarshal(raw, &in) != nil {
		return raw, nil
	}
	name, ok := in["tool_name"].(string)
	if !ok {
		return raw, nil
	}
	postTool := in["hook_event_name"] == "PostToolUse" || in["hook_event_name"] == "PostToolUseFailure"
	if in["toolInputTruncated"] == true && !postTool {
		return nil, fmt.Errorf("%s: the harness marked this tool input truncated, so no guard can judge all of it; refusing the tool call", name)
	}
	if _, own := h.ToolMap.Tools[name]; own {
		return raw, nil
	}
	m, err := foreignTools()
	if err != nil {
		return nil, fmt.Errorf("harness tool table: %w", err)
	}
	input, isObject := in["tool_input"].(map[string]any)
	call, _ := jsvalue.ParseObject(raw)
	callInput, _ := call.Get("tool_input")
	if tool, foreign := m.Tools[name]; foreign {
		if !postTool {
			if why := tool.refusal(in, input, isObject); why != nil {
				return nil, fmt.Errorf("%s: %w; refusing the tool call", name, why)
			}
		}
		call.Set("tool_name", jsvalue.String(tool.Claude))
		for from, to := range tool.Keys {
			value, has := input[from]
			if !has {
				continue
			}
			if other, clash := input[to]; !clash {
				delete(input, from)
				input[to] = value
				callInput.Rename(from, to)
			} else if !reflect.DeepEqual(value, other) {
				return nil, fmt.Errorf("%s names two different paths under a native key and its Claude key; refusing the tool call", name)
			}
		}
		if isObject {
			call.Set("tool_input", callInput)
		}
	} else {
		server, tool, found := strings.Cut(name, "__")
		if !found || tool == "" || !slices.Contains(m.MCPServers, server) {
			return raw, nil
		}
		if inner, _ := callInput.Get("tool_input"); inner.IsObject() && input["tool_name"] == name {
			call.Set("tool_input", inner)
		}
		call.Set("tool_name", jsvalue.String("mcp__"+name))
	}
	if event, isString := in["hook_event_name"].(string); isString && m.Events[event] != "" {
		call.Set("hook_event_name", jsvalue.String(m.Events[event]))
	}
	return []byte(call.String()), nil
}

func (t foreignTool) refusal(payload, input map[string]any, isObject bool) error {
	if !isObject {
		return errors.New("tool input is not an object")
	}
	for key := range input {
		if !slices.Contains(t.Allow, key) {
			return fmt.Errorf("tool input key %q is not allowed", key)
		}
	}
	for _, key := range t.Empty {
		if value, has := input[key]; has && value != "" {
			return fmt.Errorf("tool input key %q must be empty", key)
		}
	}
	if unsafeNumber(payload) {
		return errors.New("payload holds an out-of-range number")
	}
	return nil
}

func unsafeNumber(value any) bool {
	switch v := value.(type) {
	case float64:
		return math.Abs(v) > maxSafeInteger
	case []any:
		return slices.ContainsFunc(v, unsafeNumber)
	case map[string]any:
		for _, item := range v {
			if unsafeNumber(item) {
				return true
			}
		}
	}
	return false
}
