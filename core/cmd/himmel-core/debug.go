package main

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"slices"

	"himmel/core/internal/shell"
)

func debugShell(args []string, stdin io.Reader, stdout io.Writer) error {
	ast := slices.Equal(args, []string{"shell", "--ast"})
	if !ast && !slices.Equal(args, []string{"shell"}) {
		return errors.New("usage: himmel-core debug shell [--ast]")
	}
	file, err := shell.Parse(stdin)
	if err != nil {
		return err
	}
	if ast {
		return shell.WriteAST(stdout, file)
	}
	stmts, err := shell.Model(file, shell.Env{Home: os.Getenv("HOME")})
	if err != nil {
		return err
	}
	return json.NewEncoder(stdout).Encode(stmts)
}
