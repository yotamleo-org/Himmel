package probe

import (
	"errors"
	"strings"
)

// ErrMalformed marks a value that is not a finite decimal in range.
var ErrMalformed = errors.New("malformed decimal")

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func atoi(s string) int64 {
	var n int64
	for i := 0; i < len(s); i++ {
		n = n*10 + int64(s[i]-'0')
	}
	return n
}

func pow10(n int) int64 {
	p := int64(1)
	for ; n > 0; n-- {
		p *= 10
	}
	return p
}

// scaled returns ceil(value * 10^scale) from decimal digits, never a float.
// Only plain "I" or "I.F" is accepted.
func scaled(s string, scale int) (int64, error) { return scaledMode(s, scale, true) }

// floorScaled is scaled, rounding down.
func floorScaled(s string, scale int) (int64, error) { return scaledMode(s, scale, false) }

func scaledMode(s string, scale int, ceil bool) (int64, error) {
	intPart, frac, hasDot := strings.Cut(s, ".")
	if !isDigits(intPart) || (hasDot && !isDigits(frac)) {
		return 0, ErrMalformed
	}
	intPart = strings.TrimLeft(intPart, "0")
	if len(intPart) > 12 {
		return 0, ErrMalformed
	}
	for len(frac) < scale {
		frac += "0"
	}
	n := atoi(intPart)*pow10(scale) + atoi(frac[:scale])
	if ceil && strings.Trim(frac[scale:], "0") != "" {
		n++
	}
	return n, nil
}

// ParsePercentCP converts decimal text to centi-points, ceil(100 x value):
// "80.01" is 8001 and "84.999" is 8500. Only [min,max] is accepted; signs,
// exponents, NaN, Inf and empty text are malformed.
func ParsePercentCP(s string, min, max int) (int, error) {
	cp, err := scaled(s, 2)
	if err != nil {
		return 0, err
	}
	if cp < int64(min)*100 || cp > int64(max)*100 {
		return 0, ErrMalformed
	}
	return int(cp), nil
}

// ParseMicros converts a non-negative decimal amount to millionths, rounding up.
func ParseMicros(s string) (int64, error) { return scaled(s, 6) }
