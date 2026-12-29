// Command route-replay runs the offline route replay of E.1. It reads files
// only: there is no live mode, and it exits 1 on any red result.
package main

import (
	"flag"
	"fmt"
	"os"

	"himmel/controlplane/internal/route/replay"
)

func main() {
	fx := flag.String("fixtures", "", "frozen fixtures directory")
	corpus := flag.String("corpus", "", "cadence and route ledger directory")
	repo := flag.String("repo", "", "checkout holding the pinned pre-cutover programs")
	flag.Parse()
	rep, err := replay.Run(replay.Config{FixturesDir: *fx, CorpusDir: *corpus, RepoRoot: *repo})
	if err != nil {
		fmt.Fprintln(os.Stderr, "route-replay:", err)
		os.Exit(2)
	}
	fmt.Print(rep.Text)
	if rep.Failed() {
		os.Exit(1)
	}
}
