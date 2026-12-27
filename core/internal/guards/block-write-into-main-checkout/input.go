package maincheckout

import (
	"bytes"
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"
)

type member struct {
	key   string
	value *value
}

type value struct {
	kind   byte
	text   string
	items  []*value
	object []member
}

var errJSON = errors.New("not JSON")

const maxDepth = 10000

type reader struct {
	s     string
	depth int
}

func documents(data []byte) ([]*value, error) {
	r := reader{s: strings.TrimPrefix(toUTF8(string(data)), "\ufeff")}
	var out []*value
	for {
		r.space()
		if r.s == "" {
			return out, nil
		}
		v, err := r.value()
		if err != nil {
			return out, err
		}
		out = append(out, v)
	}
}

// toUTF8 replaces invalid bytes the way jq does: one mark for a cut-off or
// out-of-range sequence.
func toUTF8(s string) string {
	if utf8.ValidString(s) {
		return s
	}
	var b strings.Builder
	for i := 0; i < len(s); {
		if r, n := utf8.DecodeRuneInString(s[i:]); r != utf8.RuneError || n > 1 {
			b.WriteString(s[i : i+n])
			i += n
			continue
		}
		want := 0
		switch c := s[i]; {
		case c >= 0xc2 && c <= 0xdf:
			want = 1
		case c >= 0xe0 && c <= 0xef:
			want = 2
		case c >= 0xf0 && c <= 0xf4:
			want = 3
		}
		i++
		for ; want > 0 && i < len(s) && s[i]&0xc0 == 0x80; want-- {
			i++
		}
		b.WriteString("\ufffd")
	}
	return b.String()
}

func (r *reader) space() { r.s = strings.TrimLeft(r.s, " \t\r\n") }

func (r *reader) value() (*value, error) {
	r.space()
	if r.s == "" {
		return nil, errJSON
	}
	switch r.s[0] {
	case '"':
		t, err := r.str()
		return &value{kind: 's', text: t}, err
	case '[', '{':
		return r.container()
	}
	n := strings.IndexAny(r.s, " \t\r\n[]{},:\"")
	if n < 0 {
		n = len(r.s)
	}
	word := r.s[:n]
	r.s = r.s[n:]
	switch word {
	case "null":
		return &value{kind: 'n'}, nil
	case "nan":
		return &value{kind: '0', text: "null"}, nil
	case "true":
		return &value{kind: 't', text: word}, nil
	case "false":
		return &value{kind: 'f', text: word}, nil
	}
	return number(word)
}

func number(word string) (*value, error) {
	low := strings.ToLower(strings.TrimLeft(word, "+-"))
	if len(word)-len(low) > 1 {
		return nil, errJSON
	}
	switch low {
	case "nan":
		return &value{kind: '0', text: "null"}, nil
	case "inf", "infinity":
		text := "1.7976931348623157e+308"
		if word[0] == '-' {
			text = "-" + text
		}
		return &value{kind: '0', text: text}, nil
	}
	if low == "" || strings.Trim(low, "0123456789.e+-") != "" {
		return nil, errJSON
	}
	f, err := strconv.ParseFloat(word, 64)
	if err != nil && !errors.Is(err, strconv.ErrRange) {
		return nil, errJSON
	}
	if strings.Trim(word, "0123456789") == "" && (word == "0" || word[0] != '0') {
		return &value{kind: '0', text: word}, nil
	}
	return &value{kind: '0', text: strconv.FormatFloat(f, 'g', 17, 64)}, nil
}

func (r *reader) container() (*value, error) {
	v := &value{kind: r.s[0]}
	r.s = r.s[1:]
	if r.depth++; r.depth > maxDepth {
		return nil, errJSON
	}
	end := byte(']')
	if v.kind == '{' {
		end = '}'
	}
	for first := true; ; first = false {
		r.space()
		if r.s == "" {
			return nil, errJSON
		}
		if r.s[0] == end && first {
			break
		}
		if !first {
			c := r.s[0]
			r.s = r.s[1:]
			if c == end {
				r.depth--
				return v, nil
			}
			if c != ',' {
				return nil, errJSON
			}
			r.space()
		}
		if v.kind == '[' {
			x, err := r.value()
			if err != nil {
				return nil, err
			}
			v.items = append(v.items, x)
			continue
		}
		if at(r.s, 0) != '"' {
			return nil, errJSON
		}
		key, err := r.str()
		if err != nil {
			return nil, err
		}
		r.space()
		if at(r.s, 0) != ':' {
			return nil, errJSON
		}
		r.s = r.s[1:]
		x, err := r.value()
		if err != nil {
			return nil, err
		}
		v.set(key, x)
	}
	r.s = r.s[1:]
	r.depth--
	return v, nil
}

func (v *value) set(key string, x *value) {
	for i := range v.object {
		if v.object[i].key == key {
			v.object[i].value = x
			return
		}
	}
	v.object = append(v.object, member{key, x})
}

func (r *reader) str() (string, error) {
	var b strings.Builder
	s := r.s[1:]
	for {
		i := 0
		for i < len(s) && s[i] != '"' && s[i] != '\\' && s[i] >= ' ' {
			i++
		}
		b.WriteString(s[:i])
		s = s[i:]
		if s == "" || s[0] < ' ' {
			return "", errJSON
		}
		if s[0] == '"' {
			r.s = s[1:]
			return b.String(), nil
		}
		if len(s) < 2 {
			return "", errJSON
		}
		c := s[1]
		s = s[2:]
		if c != 'u' {
			i := strings.IndexByte(`"\/bfnrt`, c)
			if i < 0 {
				return "", errJSON
			}
			b.WriteByte("\"\\/\b\f\n\r\t"[i])
			continue
		}
		u, ok := hex4(s)
		if !ok {
			return "", errJSON
		}
		s = s[4:]
		if u >= 0xd800 && u < 0xdc00 {
			low, ok := uint64(0), false
			if strings.HasPrefix(s, `\u`) {
				low, ok = hex4(s[2:])
			}
			if !ok || low < 0xdc00 || low > 0xdfff {
				return "", errJSON
			}
			s = s[6:]
			u = 0x10000 + (u-0xd800)<<10 + (low - 0xdc00)
		}
		b.WriteRune(rune(u))
	}
}

func hex4(s string) (uint64, bool) {
	if len(s) < 4 {
		return 0, false
	}
	u, err := strconv.ParseUint(s[:4], 16, 32)
	return u, err == nil
}

func (v *value) get(key string) *value {
	if v == nil || v.kind != '{' {
		return nil
	}
	for _, m := range v.object {
		if m.key == key {
			return m.value
		}
	}
	return nil
}

func (v *value) truthy() bool { return v != nil && v.kind != 'n' && v.kind != 'f' }

func (v *value) print() string {
	if v.kind == 's' {
		return v.text
	}
	var b strings.Builder
	v.write(&b, "\n")
	return b.String()
}

var escapeJSON = strings.NewReplacer(`"`, `\"`, `\`, `\\`, "\b", `\b`, "\f", `\f`, "\n", `\n`, "\r", `\r`, "\t", `\t`, "\x7f", `\u007f`)

func quoteJSON(s string) string {
	s = escapeJSON.Replace(s)
	for c := range byte(' ') {
		s = strings.ReplaceAll(s, string(c), `\u00`+string("01"[c>>4])+string("0123456789abcdef"[c&15]))
	}
	return `"` + s + `"`
}

func (v *value) write(b *strings.Builder, indent string) {
	inner := indent + "  "
	switch {
	case v.kind == 's':
		b.WriteString(quoteJSON(v.text))
	case v.kind == 'n':
		b.WriteString("null")
	case v.kind == '[' && len(v.items) == 0:
		b.WriteString("[]")
	case v.kind == '[':
		for i, x := range v.items {
			b.WriteByte("[,"[min(i, 1)])
			b.WriteString(inner)
			x.write(b, inner)
		}
		b.WriteString(indent + "]")
	case v.kind == '{' && len(v.object) == 0:
		b.WriteString("{}")
	case v.kind == '{':
		for i, m := range v.object {
			b.WriteByte("{,"[min(i, 1)])
			b.WriteString(inner + quoteJSON(m.key) + ": ")
			m.value.write(b, inner)
		}
		b.WriteString(indent + "}")
	default:
		b.WriteString(v.text)
	}
}

func each(docs []*value, pick func(*value) *value) string {
	var b strings.Builder
	for _, d := range docs {
		if v := pick(d); v.truthy() {
			b.WriteString(v.print())
			b.WriteByte('\n')
		}
	}
	return chomp(strings.ReplaceAll(b.String(), "\x00", ""))
}

func toolName(d *value) *value {
	if v := d.get("tool_name"); v.truthy() || d.kind != '{' {
		return onlyString(v)
	}
	return &value{kind: 's'}
}

func onlyString(v *value) *value {
	if v != nil && v.kind == 's' {
		return v
	}
	return nil
}

func (g *guard) read(data []byte) bool {
	docs, err := documents(bytes.ReplaceAll(data, []byte{0}, nil))
	command := func(d *value) *value { return d.get("tool_input").get("command") }
	if g.sourced {
		g.tool = each(docs, func(d *value) *value { return d.get("tool_name") })
		if !oneOf(g.tool, "Bash", "PowerShell", "") {
			return false
		}
		if g.cmd = each(docs, command); g.cmd == "" {
			return false
		}
	} else {
		const name = "block-write-into-main-checkout: "
		g.tool = each(docs, toolName)
		if err != nil || !namesTool(docs) || g.tool == "" {
			g.refuse(name + "malformed hook input (not a JSON object with a tool_name) — refusing\n")
		}
		if !oneOf(g.tool, "Bash", "PowerShell") {
			return false
		}
		g.cmd = each(docs, func(d *value) *value { return onlyString(command(d)) })
		if g.cmd == "" {
			g.refuse(name + g.tool + " input carries no tool_input.command — refusing\n")
		}
	}
	g.cwd = each(docs, func(d *value) *value {
		if v := d.get("tool_input").get("cwd"); v.truthy() {
			return v
		}
		return d.get("cwd")
	})
	if g.cwd == "" {
		g.cwd = g.pwd
	}
	return true
}

func namesTool(docs []*value) bool {
	if len(docs) == 0 {
		return false
	}
	last := docs[len(docs)-1]
	if last.kind != '{' {
		return false
	}
	v := last.get("tool_name")
	return !v.truthy() || v.kind == 's'
}
