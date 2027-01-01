package dispatch

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"himmel/core/internal/safefs"
)

const (
	pinRel     = "scripts/hooks/lib/phase-pin.sh"
	wrapperRel = "scripts/himmel/phase-entry.sh"
	pinShell   = "# shellcheck shell=bash"
)

var (
	pinProgram = regexp.MustCompile(`\Aexport PHASE_PIN_PROGRAM=[0-9a-f]{64}\z`)
	pinSystem  = regexp.MustCompile(`\Aexport PHASE_PIN_PROGRAM_((?:darwin|linux)_(?:amd64|arm64))=[0-9a-f]{64}\z`)
	pinWrapper = regexp.MustCompile(`\Aexport PHASE_PIN_WRAPPER=([0-9a-f]{64})\z`)
	pinEntry   = regexp.MustCompile(`\Aexport PHASE_PIN_ENTRY='([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)?) ([0-9a-f]{64}) ([0-9a-f]{64})'\z`)
)

type pinnedEntry struct{ index, checks string }

type pinFile struct {
	wrapper string
	entries map[string]pinnedEntry
}

func parsePin(body []byte) (pinFile, error) {
	p := pinFile{entries: map[string]pinnedEntry{}}
	lines := strings.Split(string(body), "\n")
	if len(lines) < 4 || lines[len(lines)-1] != "" || lines[0] != pinShell || !pinProgram.MatchString(lines[1]) {
		return p, fmt.Errorf("the pin file %s has another form", pinRel)
	}
	at, last := 2, ""
	for ; ; at++ {
		m := pinSystem.FindStringSubmatch(lines[at])
		if m == nil {
			break
		}
		if m[1] <= last {
			return p, fmt.Errorf("the pin file %s has another form in line %d", pinRel, at+1)
		}
		last = m[1]
	}
	wrapper := pinWrapper.FindStringSubmatch(lines[at])
	if wrapper == nil {
		return p, fmt.Errorf("the pin file %s has another form in line %d", pinRel, at+1)
	}
	p.wrapper = wrapper[1]
	last = ""
	for i, line := range lines[at+1 : len(lines)-1] {
		m := pinEntry.FindStringSubmatch(line)
		if m == nil || m[1] <= last {
			return p, fmt.Errorf("the pin file %s has another form in line %d", pinRel, at+i+2)
		}
		last = m[1]
		p.entries[last] = pinnedEntry{index: m[2], checks: m[3]}
	}
	return p, nil
}

// checkPin compares the index, its list of checks and the wrapper with the
// pin file, and the pin file with the session record. It returns the list, or
// false for an entry after a call that has no line in the pin file.
func (r *run) checkPin(indexPath string, index []byte) (list string, pinned bool, err error) {
	blocking := IsBlocking(r.event)
	path := filepath.Join(r.opts.Project, pinRel)
	if !blocking && absent(path) {
		return "", false, nil
	}
	read := func() ([]byte, error) { return r.record.ReadRecorded(pinRel) }
	if !blocking {
		read = func() ([]byte, error) { return safefs.ReadPath(path) }
	}
	body, err := read()
	if err != nil {
		return "", true, fmt.Errorf("the pin file: %w", err)
	}
	pin, err := parsePin(body)
	if err != nil {
		return "", true, err
	}
	base, _ := strings.CutSuffix(indexPath, ".json")
	name := filepath.Base(base)
	entry, held := pin.entries[name]
	if base == indexPath || !held {
		if !blocking {
			return "", false, nil
		}
		return "", true, fmt.Errorf("the pin file has no line for the index %s", filepath.Base(indexPath))
	}
	if !blocking {
		recorded, err := r.record.ReadRecorded(pinRel)
		if err == nil && !bytes.Equal(recorded, body) {
			err = errors.New("it changed while it was read")
		}
		if err != nil {
			return "", true, fmt.Errorf("the pin file: %w", err)
		}
	}
	checks, err := safefs.ReadPath(base + ".checks")
	if err != nil {
		return "", true, fmt.Errorf("the list of checks: %w", err)
	}
	wrapper, err := safefs.ReadPath(filepath.Join(r.opts.Project, wrapperRel))
	if err != nil {
		return "", true, fmt.Errorf("the wrapper: %w", err)
	}
	for _, f := range []struct {
		what string
		body []byte
		want string
	}{{"index", index, entry.index}, {"list of checks", checks, entry.checks}, {"wrapper", wrapper, pin.wrapper}} {
		if sum := sha256.Sum256(f.body); hex.EncodeToString(sum[:]) != f.want {
			return "", true, fmt.Errorf("the %s differs from the pin file", f.what)
		}
	}
	return string(checks), true, nil
}

func absent(path string) bool {
	_, err := os.Lstat(path)
	return errors.Is(err, os.ErrNotExist)
}

func listOf(members []member) string {
	var b strings.Builder
	for _, m := range members {
		b.WriteString(m.base + "\n")
	}
	return b.String()
}
