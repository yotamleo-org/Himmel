// Command himmel-core is himmel's native hook runtime.
//
// Exit contract (spec 4.2.1): 0 is an allow, and 42 is a deliberate deny,
// written only after a complete JSON decision. Any other status, including
// exitUsage, is a crash that the launcher fails closed.
package main

import (
	"fmt"
	"io"
	"os"

	"himmel/core/internal/cli"
)

const (
	exitOK = 0
	// exitUsage matches Go's own usage-error status, so a bad call can never
	// read as a deny.
	exitUsage = 2
)

const usage = "usage: himmel-core <command> [flags]\n\ncommands:\n  debug shell [--ast]   read Bash from stdin and print its model or typed AST\n  version [--json]   build, triple, shell parser, schemas and index formats\n"

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		fmt.Fprint(stderr, usage)
		return exitUsage
	}
	var err error
	switch args[0] {
	case "debug":
		err = debugShell(args[1:], os.Stdin, stdout)
	case "version":
		err = cli.RunVersion(args[1:], stdout)
	default:
		fmt.Fprintf(stderr, "himmel-core: unknown command %q\n%s", args[0], usage)
		return exitUsage
	}
	if err != nil {
		fmt.Fprintf(stderr, "himmel-core %s: %v\n", args[0], err)
		return exitUsage
	}
	return exitOK
}
