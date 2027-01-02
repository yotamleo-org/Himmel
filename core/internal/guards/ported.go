package guards

import (
	_ "embed"
	"strings"
)

//go:embed ported.sha256
var portedList string

//go:embed ported.code
var portedCode string

// PortedFile is one line of the list. Blob is git's name for the same bytes,
// the sum that a session record holds and a run computes anyway. Code is the
// sum of the script without its comments, empty for a file that is no script.
type PortedFile struct{ SHA256, Blob, Path, Code string }

// Ported is the list: the files by the check's file name, and the names in order.
func Ported() (files map[string][]PortedFile, names []string) {
	code := map[string]string{}
	for line := range strings.SplitSeq(portedCode, "\n") {
		if part := strings.Fields(line); len(part) == 2 {
			code[part[1]] = part[0]
		}
	}
	files = map[string][]PortedFile{}
	for line := range strings.SplitSeq(portedList, "\n") {
		switch part := strings.Fields(line); {
		case len(part) == 2 && part[0] == "check":
			names = append(names, part[1])
		case len(part) == 3 && len(names) > 0:
			check := names[len(names)-1]
			files[check] = append(files[check], PortedFile{part[0], part[1], part[2], code[part[1]]})
		}
	}
	return files, names
}
