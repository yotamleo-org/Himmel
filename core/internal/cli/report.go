package cli

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"himmel/core/internal/dispatch"
)

const (
	ExitFault = 44
	// ExitHandedBack is no fault: the caller runs the check's bash file.
	ExitHandedBack = 45
)

func asksForReport(args []string) bool {
	for _, arg := range args {
		name, _, _ := strings.Cut(strings.TrimLeft(arg, "-"), "=")
		if name == "report" && strings.HasPrefix(arg, "-") {
			return true
		}
	}
	return false
}

func fault(stderr io.Writer, cause any) int {
	_, _ = fmt.Fprintf(stderr, "himmel hook: %s\n", strings.Join(strings.Fields(fmt.Sprint(cause)), " "))
	return ExitFault
}

type outcome struct {
	entry dispatch.Entry
	err   error
}

func runReported(o dispatch.Options, hio HookIO) int {
	decided := make(chan outcome, 1)
	go func() { decided <- decide(o, hio.Stdin) }()
	d, ok := await(hio.Ending, decided, decidesWithin)
	if ok && errors.Is(d.err, dispatch.ErrHandedBack) {
		return ExitHandedBack
	}
	if !ok || d.err != nil {
		writeWhy(hio.Env, hio.Ending.cause(d.err))
		return fault(hio.Stderr, hio.Ending.cause(d.err))
	}
	written := make(chan int, 1)
	go func() { written <- writeAnswer(o.ReportPath, d.entry, hio) }()
	status, ok := await(hio.Ending, written, writesWithin)
	if !ok {
		_ = os.Remove(o.ReportPath)
		writeWhy(hio.Env, hio.Ending.cause(nil))
		time.AfterFunc(faultWithin, func() { os.Exit(ExitFault) })
		return fault(hio.Stderr, hio.Ending.cause(nil))
	}
	return status
}

func decide(o dispatch.Options, stdin io.Reader) (d outcome) {
	defer func() {
		if p := recover(); p != nil {
			d.err = fmt.Errorf("%v", p)
		}
	}()
	if err := clearReport(o.ReportPath); err != nil {
		return outcome{err: err}
	}
	payload, err := io.ReadAll(stdin)
	if err != nil {
		return outcome{err: fmt.Errorf("reading the input: %w", err)}
	}
	kept := string(payload)
	asked.Store(&kept)
	d.entry, d.err = dispatch.RunEntry(o, payload)
	return d
}

func writeAnswer(path string, e dispatch.Entry, hio HookIO) int {
	writeReport(path, e)
	if n, err := hio.Stdout.Write(e.Stdout); (err != nil || n != len(e.Stdout)) && !e.Deny {
		return fault(hio.Stderr, "the answer could not be written")
	}
	_, _ = io.WriteString(hio.Stderr, e.Stderr)
	if e.Deny {
		return ExitDeny
	}
	return 0
}

func clearReport(path string) error {
	if st, err := os.Lstat(path); err == nil && st.IsDir() {
		return fmt.Errorf("the report: %s is a folder", path)
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf("the report: %w", err)
	}
	f, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp-*")
	if err != nil {
		return fmt.Errorf("the report: %w", err)
	}
	_ = f.Close()
	return os.Remove(f.Name())
}

// writeReport lists the entry's rows in order. "ran" stands for a check that
// answered and for a row its trigger left out, which had nothing to say.
func writeReport(path string, e dispatch.Entry) {
	var b strings.Builder
	for _, check := range e.Ran {
		word := "ran "
		if check.Fault {
			word = "fault "
		}
		b.WriteString(word + check.Name + "\n")
	}
	if e.Deny {
		b.WriteString("deny " + e.Ran[len(e.Ran)-1].Name + "\n")
	} else {
		b.WriteString("allow\n")
	}
	_ = os.MkdirAll(filepath.Dir(path), 0o700)
	f, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp-*")
	if err != nil {
		return
	}
	_, err = f.WriteString(b.String())
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(f.Name(), path)
	}
	if err != nil {
		_ = os.Remove(f.Name())
	}
}
