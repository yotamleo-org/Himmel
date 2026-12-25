package cli

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"himmel/core/internal/dispatch"
)

const ExitFault = 44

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

func runReported(o dispatch.Options, hio HookIO) (status int) {
	defer func() {
		if p := recover(); p != nil {
			status = fault(hio.Stderr, p)
		}
	}()
	if err := clearReport(o.ReportPath); err != nil {
		return fault(hio.Stderr, err)
	}
	payload, err := io.ReadAll(hio.Stdin)
	if err != nil {
		return fault(hio.Stderr, fmt.Errorf("reading the input: %w", err))
	}
	e, err := dispatch.RunEntry(o, payload)
	if err != nil {
		return fault(hio.Stderr, err)
	}
	if err := writeReport(o.ReportPath, e); err != nil {
		return fault(hio.Stderr, err)
	}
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

func writeReport(path string, e dispatch.Entry) error {
	var b strings.Builder
	for _, name := range e.Ran {
		b.WriteString("ran " + name + "\n")
	}
	if e.Deny {
		b.WriteString("deny " + e.Ran[len(e.Ran)-1] + "\n")
	} else {
		b.WriteString("allow\n")
	}
	f, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp-*")
	if err != nil {
		return fmt.Errorf("the report: %w", err)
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
		return fmt.Errorf("the report: %w", err)
	}
	return nil
}
