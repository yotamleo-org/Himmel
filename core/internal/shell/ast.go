package shell

import (
	"io"

	"mvdan.cc/sh/v3/syntax"
	"mvdan.cc/sh/v3/syntax/typedjson"
)

// WriteAST prints what `shfmt --to-json` prints. The library is the release
// of the shfmt that the repository pins, so the two agree byte for byte.
func WriteAST(w io.Writer, file *syntax.File) error {
	return typedjson.EncodeOptions{Indent: "\t"}.Encode(w, file)
}
