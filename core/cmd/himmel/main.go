// Command himmel is himmel's native hook runtime.
//
// Exit contract (spec 4.2.1): 0 allows and 42 refuses. A refusal carries a
// complete JSON decision or, with --report, may give only a reason on stderr.
// Exit 44 means no decision, for example after a signal or when --report
// needs --left-ms before a call and it is missing. The launcher treats any
// other status as a crash and fails closed.
package main

import (
	"fmt"
	"os"
	"runtime/debug"
	"time"

	"himmel/core/internal/cli"
)

const (
	exitOK = 0
	// exitUsage matches Go's own usage-error status. It carries no decision.
	exitUsage = 2
)

const usage = "usage: himmel <command> [flags]\n\ncommands:\n  debug shell [--ast | --code-sum]   read Bash from stdin and print its model, typed AST or the sum of its code without comments\n  version [--json]   build, triple, shell parser, schemas and index formats\n  config resolve     effective guard modes and policy limits\n  config validate    validate a control document\n  state              how often each ported check answered in Go\n  hook               answer one hook event (exit 0 allow, 42 deny, with --report 44 undecided)\n"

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
		if os.Getenv("GOGC") == "" && os.Getenv("GOMEMLIMIT") == "" {
			debug.SetGCPercent(-1)
			debug.SetMemoryLimit(256 << 20)
		}
		streams.Ending = cli.EndOnSignal()
		return cli.RunHook(args[1:], streams)
	case "debug":
		err = debugShell(args[1:], streams.Stdin, stdout)
	case "version":
		err = cli.RunVersion(args[1:], stdout)
	case "state":
		err = cli.RunState(args[1:], streams.Env, stdout)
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
