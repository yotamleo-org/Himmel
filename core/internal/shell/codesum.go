package shell

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"

	"mvdan.cc/sh/v3/syntax"
)

// CodeSum is the sha256 of a script without its comments, blank lines and
// indentation. Two scripts with one sum run the same commands.
func CodeSum(src []byte) (string, error) {
	file, err := syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(bytes.NewReader(src), "")
	if err != nil {
		return "", err
	}
	var code bytes.Buffer
	if err := syntax.NewPrinter(syntax.Minify(true)).Print(&code, file); err != nil {
		return "", err
	}
	sum := sha256.Sum256(code.Bytes())
	return hex.EncodeToString(sum[:]), nil
}
