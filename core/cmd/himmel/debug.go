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
	if slices.Equal(args, []string{"shell", "--code-sum"}) {
		src, err := io.ReadAll(stdin)
		if err != nil {
			return err
		}
		sum, err := shell.CodeSum(src)
		if err != nil {
			return err
		}
		_, err = io.WriteString(stdout, sum+"\n")
		return err
	}
	ast := slices.Equal(args, []string{"shell", "--ast"})
	if !ast && !slices.Equal(args, []string{"shell"}) {
		return errors.New("usage: himmel debug shell [--ast | --code-sum]")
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
