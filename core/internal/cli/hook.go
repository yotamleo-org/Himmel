package cli

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"himmel/core/internal/config"
	"himmel/core/internal/dispatch"
	"himmel/core/internal/telemetry"
)

const (
	ExitDeny  = 42
	exitCrash = 1
	exitUsage = 2
)

const maxLeftMS = 60 * 60 * 1000

var errTimeLeft = errors.New("--left-ms")

const hookUsage = "usage: himmel hook --harness <claude|codex|antigravity> --event <event> [--project <dir>] [--index <file> [--left-ms <1-3600000>] [--report <file>] | --chain [--entry-timeout-s=<61-600>] <member>...] [--registry <file>] [--config <file>] [--engine-record <file>] [--overlay <file>] [--state-dir <dir>] [--launcher <file>]"

type HookIO struct {
	Stdin  io.Reader
	Stdout io.Writer
	Stderr io.Writer
	Env    []string
	Start  time.Time
	// LoginHome is supplied only by tests. The CLI always resolves the account home.
	LoginHome string
	Ending    *Ending
}

// RunHook returns 0 for an allow, ExitDeny for a refusal and ExitFault for
// no decision. Without --report, ExitDeny requires a complete JSON decision
// on stdout. With --report, a reason on stderr alone can suffice.
func RunHook(args []string, hio HookIO) int {
	if hio.Ending == nil {
		hio.Ending = &Ending{}
	} else if !asksForReport(args) {
		go func() {
			<-hio.Ending.done
			os.Exit(fault(hio.Stderr, hio.Ending.cause(nil)))
		}()
	}
	o, err := parseHook(args, hio.Env, hio.LoginHome)
	if err != nil && (asksForReport(args) || errors.Is(err, errTimeLeft)) {
		return fault(hio.Stderr, err)
	}
	if err != nil {
		_, _ = fmt.Fprintf(hio.Stderr, "himmel hook: %v\n%s\n", err, hookUsage)
		return exitUsage
	}
	o.Start = hio.Start
	if o.ReportPath != "" {
		return runReported(o, hio)
	}
	if exe, executableErr := os.Executable(); executableErr == nil {
		o.CorePath = exe
	}
	payload, err := readBy(hio.Stdin, dispatch.ReadBy(o))
	if err != nil {
		cause := fmt.Sprintf("himmel hook: reading the payload: %v", err)
		_, _ = fmt.Fprintln(hio.Stderr, cause)
		return faultStatus(o, hio, cause)
	}
	d, err := dispatch.Dispatch(o, payload)
	if hio.Ending.by.Load() != nil {
		select {}
	}
	if err != nil {
		_, _ = fmt.Fprintf(hio.Stderr, "himmel hook: %v\n", err)
		return exitUsage
	}
	if d.Deny && !json.Valid(d.Stdout) {
		cause := "himmel hook: a deny without a complete JSON decision; failing closed"
		_, _ = fmt.Fprintln(hio.Stderr, cause)
		return faultStatus(o, hio, cause)
	}
	if n, err := hio.Stdout.Write(d.Stdout); err != nil || n != len(d.Stdout) {
		_, _ = fmt.Fprintf(hio.Stderr, "%shimmel hook: the answer could not be written\n", d.Stderr)
		return exitCrash
	}
	_, _ = io.WriteString(hio.Stderr, d.Stderr)
	e := d.Event
	e.Name, e.Harness, e.Blocking, e.Version, e.Start = o.Event, o.Harness, dispatch.IsBlocking(o.Event), Version, o.Start
	if e.Verdict == "" {
		e.Verdict = "allow"
	}
	if d.Deny {
		e.Exit, e.Verdict = ExitDeny, "deny"
	}
	if filepath.Base(o.StateDir) == "integrity" {
		telemetry.Write(telemetryDB(o.StateDir), e, hio.Stderr)
	}
	return e.Exit
}

// readBy reads the whole input and gives up at deadline: a caller that never
// closes it would otherwise hold the program. The reader is left behind then.
func readBy(in io.Reader, deadline time.Time) ([]byte, error) {
	type input struct {
		body []byte
		err  error
	}
	read := make(chan input, 1)
	go func() {
		body, err := io.ReadAll(in)
		read <- input{body, err}
	}()
	select {
	case got := <-read:
		return got.body, got.err
	case <-time.After(time.Until(deadline)):
		return nil, errors.New("the input did not end before the entry deadline")
	}
}

func faultStatus(o dispatch.Options, hio HookIO, cause string) int {
	if o.Harness != "claude" || !dispatch.IsBlocking(o.Event) {
		return exitCrash
	}
	answer := dispatch.Refusal(o.Harness, o.Event, cause)
	if n, err := hio.Stdout.Write(answer); err != nil || n != len(answer) {
		return exitCrash
	}
	return ExitDeny
}

func parseHook(args, env []string, loginHome string) (dispatch.Options, error) {
	var o dispatch.Options
	fs := flag.NewFlagSet("hook", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	fs.StringVar(&o.Harness, "harness", "", "")
	fs.StringVar(&o.Event, "event", "", "")
	fs.StringVar(&o.Project, "project", "", "")
	fs.StringVar(&o.IndexPath, "index", "", "")
	fs.StringVar(&o.ReportPath, "report", "", "")
	fs.StringVar(&o.Config.RegistryPath, "registry", "", "")
	fs.StringVar(&o.Config.ConfigPath, "config", "", "")
	fs.StringVar(&o.Config.EnginePath, "engine-record", "", "")
	fs.StringVar(&o.Config.OverlayPath, "overlay", "", "")
	fs.StringVar(&o.StateDir, "state-dir", "", "")
	fs.StringVar(&o.LauncherPath, "launcher", "", "")
	fs.BoolVar(&o.Lifecycle, "lifecycle", false, "")
	var leftErr error
	fs.Func("left-ms", "", func(text string) error {
		o.Left, leftErr = timeLeft(text)
		return nil
	})
	chainMode := fs.Bool("chain", false, "")
	entry := fs.String("entry-timeout-s", "", "")
	prev := ""
	seenTimeout := false
	for _, arg := range args {
		if strings.HasPrefix(strings.TrimLeft(arg, "-"), "entry-timeout-s") {
			if seenTimeout || prev != "--chain" || !strings.HasPrefix(arg, "--entry-timeout-s=") || len(arg) == len("--entry-timeout-s=") {
				return o, errors.New("one timeout may immediately follow --chain")
			}
			seenTimeout = true
		}
		prev = arg
	}
	if err := fs.Parse(args); err != nil {
		return o, err
	}
	if o.Harness == "" || o.Event == "" {
		return o, errors.New("--harness and --event are required")
	}
	if o.Lifecycle && (!*chainMode || *entry != "" || dispatch.IsBlocking(o.Event)) {
		return o, errors.New("lifecycle needs a non-blocking chain without a declared timeout")
	}
	if *chainMode {
		o.Chain = fs.Args()
		for _, word := range o.Chain {
			if strings.HasPrefix(word, "-") {
				return o, errors.New("unexpected member flag")
			}
		}
		if len(o.Chain) == 0 {
			return o, errors.New("--chain needs at least one member")
		}
		if o.IndexPath != "" {
			return o, errors.New("--chain and --index are exclusive")
		}
	} else if fs.NArg() > 0 || *entry != "" {
		return o, errors.New("members and --entry-timeout-s need --chain")
	}
	switch {
	case leftErr != nil:
		return o, leftErr
	case o.Left > 0 && o.IndexPath == "":
		return o, fmt.Errorf("%w needs --index", errTimeLeft)
	case o.Left == 0 && o.ReportPath != "" && o.IndexPath != "" && dispatch.NeedsTimeLeft(o.Event):
		return o, fmt.Errorf("%w is missing: an index on %s needs it", errTimeLeft, o.Event)
	}
	if *entry != "" {
		n, err := strconv.Atoi(*entry)
		if err != nil || strconv.Itoa(n) != *entry || n < dispatch.MinDeclaredEntryS || n > dispatch.MaxDeclaredEntryS {
			return o, fmt.Errorf("--entry-timeout-s=%s: whole seconds from %d to %d", *entry, dispatch.MinDeclaredEntryS, dispatch.MaxDeclaredEntryS)
		}
		o.EntryTimeoutS = n
	}
	if asksForReport(args) {
		if o.ReportPath == "" || o.IndexPath == "" {
			return o, errors.New("--report names a file and needs --index")
		}
		if o.Project == "" {
			o.Project = valueOf(env, "CLAUDE_PROJECT_DIR")
		}
		o.Env = env
		var err error
		o.Project, err = filepath.Abs(o.Project)
		if err != nil {
			return o, err
		}
		index := o.IndexPath
		if !filepath.IsAbs(index) {
			index = filepath.Join(o.Project, index)
		}
		indexInfo, indexErr := os.Stat(index)
		reportInfo, reportErr := os.Stat(o.ReportPath)
		if indexErr == nil && reportErr == nil && os.SameFile(indexInfo, reportInfo) {
			return o, errors.New("--report and --index must name different files")
		}
		return o, nil
	}
	o.Home = loginHome
	if o.Home == "" {
		if cfg, e := config.PolicyConfigPath(); e == nil {
			o.Home = filepath.Dir(filepath.Dir(cfg))
		}
	} else if o.Config.ConfigPath == "" {
		o.Config.ConfigPath = filepath.Join(o.Home, ".himmel", "config.json")
	}
	// Only the login home selects the runtime: $HOME is environment-controlled.
	if o.Project == "" && o.Home != "" {
		base := filepath.Join(o.Home, ".himmel")
		if _, err := os.Lstat(filepath.Join(base, "installed")); err == nil {
			program, err := filepath.EvalSymlinks(filepath.Join(base, "runtime", "active"))
			if err != nil {
				return o, err
			}
			runtime := filepath.Dir(program)
			o.Project = runtime
			o.Config.Project = valueOf(env, "CLAUDE_PROJECT_DIR")
			if o.Config.Project == "" {
				o.Config.Project, err = os.Getwd()
				if err != nil {
					return o, err
				}
			}
			// runtime is resolved, so resolve base too: a home may hold a symlink.
			if real, err := filepath.EvalSymlinks(base); err == nil && filepath.Dir(runtime) == filepath.Join(real, "runtime", "store") {
				o.ReleaseHome = real
			}
			if o.LauncherPath == "" {
				o.LauncherPath = filepath.Join(base, "bin", "himmel-hook")
			}
			if o.StateDir == "" {
				o.StateDir = filepath.Join(base, "state", "integrity")
			}
		}
	}
	if o.Project == "" {
		o.Project = valueOf(env, "CLAUDE_PROJECT_DIR")
	}
	if o.Project == "" {
		wd, err := os.Getwd()
		if err != nil {
			return o, err
		}
		o.Project = wd
	}
	if o.LauncherPath == "" {
		o.LauncherPath = filepath.Join(o.Project, "scripts", "himmel", "hook")
	}
	if o.StateDir == "" && o.Home != "" {
		o.StateDir = filepath.Join(o.Home, ".himmel", "state", "integrity")
	}
	if o.Config.Project == "" {
		o.Config.Project = o.Project
	}
	o.Config.BehaviourDir = valueOf(env, "HIMMEL_CONFIG_DIR")
	o.Env = env
	return o, nil
}

func timeLeft(text string) (time.Duration, error) {
	n, err := strconv.Atoi(text)
	if err != nil || strconv.Itoa(n) != text || n < 1 || n > maxLeftMS {
		return 0, fmt.Errorf("%w %q: whole milliseconds from 1 to %d", errTimeLeft, text, maxLeftMS)
	}
	left := time.Duration(n) * time.Millisecond
	if left < dispatch.EndsBefore {
		return 0, fmt.Errorf("%w %d: no check starts with less than %d", errTimeLeft, n, dispatch.EndsBefore.Milliseconds())
	}
	return left, nil
}

func valueOf(env []string, name string) string {
	for _, kv := range env {
		if k, v, ok := strings.Cut(kv, "="); ok && k == name {
			return v
		}
	}
	return ""
}

func telemetryDB(stateDir string) string {
	return filepath.Join(filepath.Dir(stateDir), "telemetry", "himmel-telemetry.db")
}
