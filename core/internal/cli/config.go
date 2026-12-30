package cli

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strconv"

	"himmel/core/internal/config"
	"himmel/core/internal/dispatch"
	"himmel/core/internal/safefs"
)

const configUsage = "usage: himmel config resolve --project <dir> [--guard <id> | --limit <name>] [--legacy] [--registry <file>] [--config <file>] [--engine-record <file>] [--overlay <file>] [--json]\n       himmel config validate <file>"

func RunConfig(args []string, stdout io.Writer) error {
	if len(args) == 2 && args[0] == "validate" {
		raw, err := safefs.ReadPath(args[1])
		if err != nil {
			return err
		}
		return dispatch.Validate(raw)
	}
	if len(args) == 0 || args[0] != "resolve" {
		return errors.New(configUsage)
	}
	fs := flag.NewFlagSet("config resolve", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	var o config.LoadOptions
	fs.StringVar(&o.Project, "project", "", "")
	fs.StringVar(&o.RegistryPath, "registry", "", "")
	fs.StringVar(&o.ConfigPath, "config", "", "")
	fs.StringVar(&o.EnginePath, "engine-record", "", "")
	fs.StringVar(&o.OverlayPath, "overlay", "", "")
	fs.BoolVar(&o.LegacyEnabled, "legacy", false, "")
	guard := fs.String("guard", "", "")
	limit := fs.String("limit", "", "")
	asJSON := fs.Bool("json", false, "")
	if err := fs.Parse(args[1:]); err != nil {
		return fmt.Errorf("%w\n%s", err, configUsage)
	}
	if fs.NArg() > 0 || (*guard != "" && *limit != "") {
		return errors.New(configUsage)
	}
	if o.Project == "" {
		wd, err := os.Getwd()
		if err != nil {
			return err
		}
		o.Project = wd
	}
	o.BehaviourDir = os.Getenv("HIMMEL_CONFIG_DIR")
	r, err := config.Load(o)
	if err != nil {
		return err
	}
	enc := json.NewEncoder(stdout)
	switch {
	case *guard != "":
		m := r.Guard(*guard)
		if *asJSON {
			return enc.Encode(m)
		}
		_, err = fmt.Fprintln(stdout, m.Value)
	case *limit != "":
		var l config.Limit
		if l, err = r.Limit(*limit); err != nil {
			return err
		}
		if *asJSON {
			return enc.Encode(l)
		}
		_, err = fmt.Fprintln(stdout, strconv.FormatInt(l.Value, 10))
	default:
		err = enc.Encode(r.All())
	}
	return err
}

// RunState implements `himmel state`.
func RunState(args, env []string, stdout io.Writer) error {
	if len(args) > 0 {
		return errors.New("usage: himmel state")
	}
	return dispatch.PortedState(env, stdout)
}
