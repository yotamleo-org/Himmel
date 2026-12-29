// Package cli holds himmel's subcommands.
package cli

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"runtime"
	"runtime/debug"

	// Linked so that version reports the shell parser this binary carries.
	_ "mvdan.cc/sh/v3/syntax"

	"himmel/core/internal/dispatch"
)

// Version is the release version, set at build time with
// -ldflags "-X himmel/core/internal/cli.Version=<version>".
var Version = "dev"

const shellModule = "mvdan.cc/sh/v3"

type VersionInfo struct {
	Version string `json:"version"`
	Triple  string `json:"triple"`
	Go      string `json:"go"`
	MvdanSh string `json:"mvdan_sh"`
	// Schemas maps each embedded JSON Schema to its version.
	Schemas      map[string]int `json:"schemas"`
	IndexFormats []int          `json:"index_formats"`
}

func currentVersion() VersionInfo {
	bi, _ := debug.ReadBuildInfo()
	return VersionInfo{
		Version:      Version,
		Triple:       runtime.GOOS + "-" + runtime.GOARCH,
		Go:           runtime.Version(),
		MvdanSh:      moduleVersion(bi, shellModule),
		Schemas:      dispatch.SchemaVersions(),
		IndexFormats: dispatch.IndexFormats,
	}
}

// moduleVersion returns the version of module path linked into bi, following
// a replace directive, or "" when it is not linked.
func moduleVersion(bi *debug.BuildInfo, path string) string {
	if bi == nil {
		return ""
	}
	for _, m := range bi.Deps {
		if m.Path != path {
			continue
		}
		if m.Replace != nil {
			return m.Replace.Version
		}
		return m.Version
	}
	return ""
}

func RunVersion(args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("version", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	asJSON := fs.Bool("json", false, "print JSON")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return errors.New("takes no arguments")
	}
	return writeVersion(stdout, currentVersion(), *asJSON)
}

func writeVersion(w io.Writer, v VersionInfo, asJSON bool) error {
	if asJSON {
		return json.NewEncoder(w).Encode(v)
	}
	sh := v.MvdanSh
	if sh == "" {
		sh = "not linked"
	}
	_, err := fmt.Fprintf(w, "himmel %s %s (%s, %s %s)\n", v.Version, v.Triple, v.Go, shellModule, sh)
	return err
}
