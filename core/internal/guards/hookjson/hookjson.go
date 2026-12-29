// Package hookjson reads hook input the way jq does.
package hookjson

import (
	"errors"
	"maps"
	"strconv"
	"strings"
	"unicode/utf8"
)

const maxDepth = 10000

type Kind int

const (
	Null Kind = iota
	False
	True
	Number
	String
	Array
	Object
)

type Value struct {
	Kind   Kind
	Text   string
	Items  []Value
	Keys   []string
	Fields map[string]Value
}

var (
	ErrSyntax = errors.New("the input is not JSON")
	ErrShape  = errors.New("the input has another shape")
)

func (v Value) Truthy() bool { return v.Kind != Null && v.Kind != False }

func (v Value) Get(key string) (Value, bool) {
	switch v.Kind {
	case Object:
		return v.Fields[key], true
	case Null:
		return Value{}, true
	case False, True, Number, String, Array:
	}
	return Value{}, false
}

func (v Value) Without(key string) Value {
	out := Value{Kind: v.Kind, Fields: v.Fields}
	for _, k := range v.Keys {
		if k != key {
			out.Keys = append(out.Keys, k)
		}
	}
	return out
}

func (v Value) With(key string, field Value) Value {
	out := Value{Kind: v.Kind, Keys: v.Keys, Fields: maps.Clone(v.Fields)}
	out.Fields[key] = field
	return out
}

func (v Value) Path(keys ...string) (Value, bool) {
	for _, k := range keys {
		next, ok := v.Get(k)
		if !ok {
			return Value{}, false
		}
		v = next
	}
	return v, true
}

func (v Value) Raw() string {
	if v.Kind == String {
		return v.Text
	}
	return v.Dump("  ")
}

func (v Value) ToString() string {
	if v.Kind == String {
		return v.Text
	}
	return v.Dump("")
}

func (v Value) Dump(indent string) string {
	var b strings.Builder
	v.dump(&b, indent, "\n")
	return b.String()
}

func (v Value) dump(b *strings.Builder, indent, line string) {
	switch v.Kind {
	case Null:
		b.WriteString("null")
	case False:
		b.WriteString("false")
	case True:
		b.WriteString("true")
	case Number:
		b.WriteString(v.Text)
	case String:
		quote(b, v.Text)
	case Array:
		b.WriteByte('[')
		for i, item := range v.Items {
			separate(b, i, indent, line)
			item.dump(b, indent, line+indent)
		}
		v.closeWith(b, len(v.Items), indent, line, ']')
	case Object:
		b.WriteByte('{')
		for i, key := range v.Keys {
			separate(b, i, indent, line)
			quote(b, key)
			b.WriteByte(':')
			if indent != "" {
				b.WriteByte(' ')
			}
			v.Fields[key].dump(b, indent, line+indent)
		}
		v.closeWith(b, len(v.Keys), indent, line, '}')
	}
}

func separate(b *strings.Builder, i int, indent, line string) {
	if i > 0 {
		b.WriteByte(',')
	}
	if indent != "" {
		b.WriteString(line + indent)
	}
}

func (Value) closeWith(b *strings.Builder, n int, indent, line string, end byte) {
	if n > 0 && indent != "" {
		b.WriteString(line)
	}
	b.WriteByte(end)
}

func quote(b *strings.Builder, s string) {
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"', '\\':
			b.WriteByte('\\')
			b.WriteRune(r)
		case '\b':
			b.WriteString(`\b`)
		case '\t':
			b.WriteString(`\t`)
		case '\r':
			b.WriteString(`\r`)
		case '\n':
			b.WriteString(`\n`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if r < 0x20 || r == 0x7f {
				b.WriteString(`\u00` + string("0123456789abcdef"[r>>4]) + string("0123456789abcdef"[r&15]))
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
}

type parser struct {
	s string
	i int
}

func Stream(input string) ([]Value, error) {
	p := parser{s: strings.TrimPrefix(input, "\ufeff")}
	var out []Value
	for {
		p.space()
		if p.i == len(p.s) {
			return out, nil
		}
		v, err := p.value(0)
		if err != nil {
			return out, err
		}
		out = append(out, v)
	}
}

func (p *parser) space() {
	for p.i < len(p.s) && strings.IndexByte(" \t\r\n", p.s[p.i]) >= 0 {
		p.i++
	}
}

func (p *parser) next() byte {
	p.space()
	if p.i == len(p.s) {
		return 0
	}
	return p.s[p.i]
}

func (p *parser) value(depth int) (Value, error) {
	switch c := p.next(); c {
	case 0, ',', ':', ']', '}':
		return Value{}, ErrSyntax
	case '"':
		s, err := p.str()
		return Value{Kind: String, Text: s}, err
	case '[', '{':
		if depth >= maxDepth {
			return Value{}, ErrSyntax
		}
		p.i++
		if c == '[' {
			return p.array(depth)
		}
		return p.object(depth)
	default:
		start := p.i
		for p.i < len(p.s) && strings.IndexByte(" \t\r\n,:[]{}\"", p.s[p.i]) < 0 {
			p.i++
		}
		return literal(p.s[start:p.i])
	}
}

func (p *parser) array(depth int) (Value, error) {
	v := Value{Kind: Array}
	if p.next() == ']' {
		p.i++
		return v, nil
	}
	for {
		item, err := p.value(depth + 1)
		if err != nil {
			return Value{}, err
		}
		v.Items = append(v.Items, item)
		switch p.next() {
		case ',':
			p.i++
		case ']':
			p.i++
			return v, nil
		default:
			return Value{}, ErrSyntax
		}
	}
}

func (p *parser) object(depth int) (Value, error) {
	v := Value{Kind: Object, Fields: map[string]Value{}}
	if p.next() == '}' {
		p.i++
		return v, nil
	}
	for {
		if p.next() != '"' {
			return Value{}, ErrSyntax
		}
		key, err := p.str()
		if err != nil {
			return Value{}, err
		}
		if p.next() != ':' {
			return Value{}, ErrSyntax
		}
		p.i++
		item, err := p.value(depth + 1)
		if err != nil {
			return Value{}, err
		}
		if _, seen := v.Fields[key]; !seen {
			v.Keys = append(v.Keys, key)
		}
		v.Fields[key] = item
		switch p.next() {
		case ',':
			p.i++
		case '}':
			p.i++
			return v, nil
		default:
			return Value{}, ErrSyntax
		}
	}
}

func (p *parser) str() (string, error) {
	var b strings.Builder
	p.i++
	for p.i < len(p.s) {
		switch c := p.s[p.i]; {
		case c == '"':
			p.i++
			return b.String(), nil
		case c < 0x20:
			return "", ErrSyntax
		case c == '\\':
			if err := p.escape(&b); err != nil {
				return "", err
			}
		case c < utf8.RuneSelf:
			b.WriteByte(c)
			p.i++
		default:
			r, n := decode(p.s[p.i:])
			b.WriteRune(r)
			p.i += n
		}
	}
	return "", ErrSyntax
}

func (p *parser) escape(b *strings.Builder) error {
	if p.i+1 >= len(p.s) {
		return ErrSyntax
	}
	c := p.s[p.i+1]
	if at := strings.IndexByte(`"\/bfnrt`, c); at >= 0 {
		b.WriteByte("\"\\/\b\f\n\r\t"[at])
		p.i += 2
		return nil
	}
	if c != 'u' {
		return ErrSyntax
	}
	r, ok := p.hex(p.i + 2)
	if !ok {
		return ErrSyntax
	}
	p.i += 6
	if r >= 0xd800 && r < 0xdc00 {
		low, ok := p.hex(p.i + 2)
		if !ok || !strings.HasPrefix(p.s[p.i:], `\u`) || low < 0xdc00 || low > 0xdfff {
			return ErrSyntax
		}
		p.i += 6
		r = 0x10000 + (r-0xd800)<<10 + (low - 0xdc00)
	}
	b.WriteRune(r)
	return nil
}

func (p *parser) hex(at int) (rune, bool) {
	if at+4 > len(p.s) {
		return 0, false
	}
	v, err := strconv.ParseUint(p.s[at:at+4], 16, 16)
	return rune(v), err == nil
}

func decode(s string) (r rune, size int) {
	want := 0
	switch c := s[0]; {
	case c >= 0xc2 && c <= 0xdf:
		want = 2
	case c >= 0xe0 && c <= 0xef:
		want = 3
	case c >= 0xf0 && c <= 0xf4:
		want = 4
	default:
		return utf8.RuneError, 1
	}
	for n := 1; n < want; n++ {
		if n == len(s) || s[n]&0xc0 != 0x80 {
			return utf8.RuneError, n
		}
	}
	r, _ = utf8.DecodeRuneInString(s[:want])
	return r, want
}

func literal(s string) (Value, error) {
	switch s {
	case "true":
		return Value{Kind: True}, nil
	case "false":
		return Value{Kind: False}, nil
	case "null":
		return Value{Kind: Null}, nil
	}
	sign, body := "", s
	if s[0] == '-' || s[0] == '+' {
		body = s[1:]
		if s[0] == '-' {
			sign = "-"
		}
	}
	switch strings.ToLower(body) {
	case "nan":
		return Value{Kind: Number, Text: "null"}, nil
	case "inf", "infinity":
		return Value{Kind: Number, Text: sign + "1.7976931348623157e+308"}, nil
	}
	text, ok := decimal(body)
	if !ok {
		return Value{}, ErrSyntax
	}
	return Value{Kind: Number, Text: sign + text}, nil
}

func decimal(s string) (string, bool) {
	mantissa, exponent := s, 0
	if at := strings.IndexAny(s, "eE"); at >= 0 {
		e, err := strconv.Atoi(s[at+1:])
		if err != nil {
			return "", false
		}
		mantissa, exponent = s[:at], e
	}
	whole, fraction, _ := strings.Cut(mantissa, ".")
	digits := whole + fraction
	if digits == "" || strings.Trim(digits, "0123456789") != "" {
		return "", false
	}
	exponent -= len(fraction)
	digits = strings.TrimLeft(digits, "0")
	if digits == "" {
		digits = "0"
	}
	adjusted := exponent + len(digits) - 1
	if exponent <= 0 && adjusted >= -6 {
		if exponent == 0 {
			return digits, true
		}
		if pad := 1 - exponent - len(digits); pad > 0 {
			digits = strings.Repeat("0", pad) + digits
		}
		at := len(digits) + exponent
		return digits[:at] + "." + digits[at:], true
	}
	out := digits[:1]
	if len(digits) > 1 {
		out += "." + digits[1:]
	}
	if adjusted >= 0 {
		return out + "E+" + strconv.Itoa(adjusted), true
	}
	return out + "E" + strconv.Itoa(adjusted), true
}

func Each(docs []Value, ask func(Value) (string, error)) (string, error) {
	var out []string
	var last error
	for _, doc := range docs {
		text, err := ask(doc)
		if last = err; err == nil {
			out = append(out, text)
		}
	}
	return Lines(out...), last
}

func Repair(s string) string {
	if utf8.ValidString(s) {
		return s
	}
	var b strings.Builder
	for s != "" {
		r, n := rune(s[0]), 1
		if s[0] >= utf8.RuneSelf {
			r, n = decode(s)
		}
		b.WriteRune(r)
		s = s[n:]
	}
	return b.String()
}

func Lines(parts ...string) string {
	out := strings.ReplaceAll(strings.Join(parts, "\n"), "\x00", "")
	return strings.TrimRight(out, "\n")
}
