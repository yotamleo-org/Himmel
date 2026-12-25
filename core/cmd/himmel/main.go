// Command himmel is himmel's native hook runtime.
//
// Exit contract (spec 4.2.1): 0 is an allow. A deliberate deny is 42 for
// every harness, written only after a complete JSON decision. With
// --report, for an index before a call without --left-ms, or after a signal,
// 44 says the program did not decide. Any other end, including exitUsage
// without a decision, is a crash that the launcher fails closed.
package main

import (
	"fmt"
	"os"
	"time"

	"himmel/core/internal/cli"
)

const (
	exitOK = 0
	// exitUsage matches Go's own usage-error status. It carries no decision.
	exitUsage = 2
)

const usage = "usage: himmel <command> [flags]\n\ncommands:\n  debug shell [--ast]   read Bash from stdin and print its model or typed AST\n  version [--json]   build, triple, shell parser, schemas and index formats\n  config resolve     effective guard modes and policy limits\n  config validate    validate a control document\n  hook               answer one hook event (exit 0 allow, 42 deny, with --report 44 undecided)\n"

func main() {
	os.Exit(run(os.Args[1:], cli.HookIO{Stdin: os.Stdin, Stdout: os.Stdout, Stderr: os.Stderr, Env: os.Environ(), Start: time.Now()}))
}

func run(args []string, streams cli.HookIO) int {
	stdout, stderr := streams.Stdout, streams.Stderr
	if len(args) == 0 {
		_, _ = fmt.Fprint(stderr, usage)
		return exitUsage
	}
	var err error
	switch args[0] {
	case "hook":
		streams.Ending = cli.EndOnSignal()
		return cli.RunHook(args[1:], streams)
	case "debug":
		err = debugShell(args[1:], streams.Stdin, stdout)
	case "version":
		err = cli.RunVersion(args[1:], stdout)
	case "config":
		err = cli.RunConfig(args[1:], stdout)
	default:
		_, _ = fmt.Fprintf(stderr, "himmel: unknown command %q\n%s", args[0], usage)
		return exitUsage
	}
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "himmel %s: %v\n", args[0], err)
		return exitUsage
	}
	return exitOK
}
