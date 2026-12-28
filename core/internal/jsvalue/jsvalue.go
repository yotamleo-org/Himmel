// Package jsvalue reads JSON and writes it again as JavaScript's
// JSON.parse and JSON.stringify do: keys keep their order, and only the
// characters JavaScript escapes are escaped.
package jsvalue

import (
	"cmp"
	"encoding/json"
	"math"
	"slices"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

// Value is an object, an array or, in lit, any other value as it is written.
type Value struct {
	kind  byte
	lit   string
	keys  []string
	items []Value
}

func Parse(text []byte) (Value, bool) {
	if !json.Valid(text) {
		return Value{}, false
	}
	p := parser{s: string(text)}
	return p.value(), true
}

// ParseObject returns false for every text that is not one whole object.
func ParseObject(text []byte) (Value, bool) {
	v, ok := Parse(text)
	return v, ok && v.kind == '{'
}

func Object() Value         { return Value{kind: '{'} }
func String(s string) Value { return Value{lit: quote(s)} }
func Bool(b bool) Value     { return Value{lit: strconv.FormatBool(b)} }

func (v Value) IsObject() bool { return v.kind == '{' }

func (v Value) Text() (string, bool) {
	if !strings.HasPrefix(v.lit, `"`) {
		return "", false
	}
	var s string
	err := json.Unmarshal([]byte(v.lit), &s)
	return s, err == nil
}

func (v Value) Is(b bool) bool { return v.lit == strconv.FormatBool(b) }

func (v Value) Empty() bool { return len(v.keys) == 0 }

func (v Value) Keys() []string {
	names := make([]string, len(v.keys))
	for i, k := range v.keys {
		names[i], _ = Value{lit: k}.Text()
	}
	return names
}

func (v Value) Get(key string) (Value, bool) {
	if i := slices.Index(v.keys, quote(key)); i >= 0 {
		return v.items[i], true
	}
	return Value{}, false
}

// Set keeps the place of a key that is there and puts a new one at the end.
func (v *Value) Set(key string, item Value) {
	if i := slices.Index(v.keys, quote(key)); i >= 0 {
		v.items = slices.Clone(v.items)
		v.items[i] = item
		return
	}
	v.keys, v.items = append(slices.Clip(v.keys), quote(key)), append(slices.Clip(v.items), item)
}

func (v *Value) Rename(from, to string) {
	if i := slices.Index(v.keys, quote(from)); i >= 0 {
		v.keys = slices.Clone(v.keys)
		v.keys[i] = quote(to)
	}
}

func (v Value) String() string {
	var b strings.Builder
	v.write(&b)
	return b.String()
}

func (v Value) write(b *strings.Builder) {
	if v.kind == 0 {
		b.WriteString(v.lit)
		return
	}
	b.WriteByte(v.kind)
	for i, item := range v.items {
		if i > 0 {
			b.WriteByte(',')
		}
		if v.kind == '{' {
			b.WriteString(v.keys[i])
			b.WriteByte(':')
		}
		item.write(b)
	}
	b.WriteByte(v.kind + 2)
}

// parser reads a text that json.Valid has accepted.
type parser struct {
	s string
	i int
}

func (p *parser) space() {
	for p.i < len(p.s) && strings.IndexByte(" \t\r\n", p.s[p.i]) >= 0 {
		p.i++
	}
}

func (p *parser) value() Value {
	p.space()
	switch c := p.s[p.i]; c {
	case '{', '[':
		v := Value{kind: c}
		p.i++
		for p.space(); p.s[p.i] != c+2; p.space() {
			if p.s[p.i] == ',' {
				p.i++
				p.space()
			}
			if c == '{' {
				v.keys = append(v.keys, p.text())
				p.space()
				p.i++
			}
			v.items = append(v.items, p.value())
		}
		p.i++
		v.order()
		return v
	case '"':
		return Value{lit: p.text()}
	}
	start := p.i
	for p.i < len(p.s) && strings.IndexByte(" \t\r\n,]}", p.s[p.i]) < 0 {
		p.i++
	}
	return Value{lit: number(p.s[start:p.i])}
}

func number(lit string) string {
	if c := lit[0]; c != '-' && (c < '0' || c > '9') {
		return lit
	}
	f, _ := strconv.ParseFloat(lit, 64)
	if math.IsInf(f, 0) {
		return "null"
	}
	if f == 0 {
		return "0"
	}
	b, _ := json.Marshal(f)
	return string(b)
}

// order keeps the last value of a repeated key at its first place, and puts
// the keys that are array indexes first.
func (v *Value) order() {
	if v.kind != '{' || len(v.keys) == 0 {
		return
	}
	at := make(map[string]int, len(v.keys))
	keys, items := v.keys[:0], v.items[:0]
	indexes := false
	for i, k := range v.keys {
		if j, seen := at[k]; seen {
			items[j] = v.items[i]
			continue
		}
		at[k] = len(keys)
		keys, items = append(keys, k), append(items, v.items[i])
		_, isIndex := arrayIndex(k)
		indexes = indexes || isIndex
	}
	v.keys, v.items = keys, items
	if !indexes {
		return
	}
	places := make([]int, len(keys))
	for i := range places {
		places[i] = i
	}
	slices.SortStableFunc(places, func(a, b int) int {
		x, isX := arrayIndex(keys[a])
		y, isY := arrayIndex(keys[b])
		switch {
		case isX && isY:
			return cmp.Compare(x, y)
		case isX:
			return -1
		case isY:
			return 1
		}
		return 0
	})
	v.keys, v.items = make([]string, len(keys)), make([]Value, len(keys))
	for i, from := range places {
		v.keys[i], v.items[i] = keys[from], items[from]
	}
}

func arrayIndex(key string) (uint64, bool) {
	digits := key[1 : len(key)-1]
	n, err := strconv.ParseUint(digits, 10, 32)
	return n, err == nil && n < math.MaxUint32 && strconv.FormatUint(n, 10) == digits
}

// text reads a string and returns it as JavaScript writes it.
func (p *parser) text() string {
	var b strings.Builder
	b.WriteByte('"')
	p.i++
	for p.s[p.i] != '"' {
		if p.s[p.i] != '\\' {
			r, size := utf8.DecodeRuneInString(p.s[p.i:])
			writeRune(&b, r)
			p.i += size
			continue
		}
		c := p.s[p.i+1]
		p.i += 2
		if at := strings.IndexByte("bfnrt", c); at >= 0 {
			writeRune(&b, rune("\b\f\n\r\t"[at]))
			continue
		}
		if c != 'u' {
			writeRune(&b, rune(c))
			continue
		}
		r := p.unit()
		if utf16.IsSurrogate(r) {
			if strings.HasPrefix(p.s[p.i:], `\u`) {
				back := p.i
				p.i += 2
				if pair := utf16.DecodeRune(r, p.unit()); pair != utf8.RuneError {
					b.WriteRune(pair)
					continue
				}
				p.i = back
			}
			b.WriteString(`\u` + strconv.FormatInt(int64(r), 16))
			continue
		}
		writeRune(&b, r)
	}
	p.i++
	b.WriteByte('"')
	return b.String()
}

func (p *parser) unit() rune {
	n, _ := strconv.ParseUint(p.s[p.i:p.i+4], 16, 16)
	p.i += 4
	return rune(n)
}

func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		writeRune(&b, r)
	}
	b.WriteByte('"')
	return b.String()
}

func writeRune(b *strings.Builder, r rune) {
	const hex = "0123456789abcdef"
	at := strings.IndexRune("\b\f\n\r\t\"\\", r)
	switch {
	case r == utf8.RuneError:
		b.WriteRune(r)
	case at >= 0:
		b.WriteByte('\\')
		b.WriteByte(`bfnrt"\`[at])
	case r < ' ':
		b.WriteString(`\u00`)
		b.WriteByte(hex[r>>4])
		b.WriteByte(hex[r&15])
	default:
		b.WriteRune(r)
	}
}
