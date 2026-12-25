package dispatch

import (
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
)

var pinForm = regexp.MustCompile(`\APHASE_PIN_PROGRAM=[0-9a-f]{64}\nPHASE_PIN_INDEX=([0-9a-f]{64})\nPHASE_PIN_CHECKS=([0-9a-f]{64})\nPHASE_PIN_WRAPPER=([0-9a-f]{64})\n\z`)

// checkPin compares the index, its list of checks and the wrapper with the
// pin file, and the pin file with the session record. It returns the list, or
// false for an entry without a pin.
func (r *run) checkPin(indexPath string, index []byte) (list string, pinned bool, err error) {
	if !IsBlocking(r.event) {
		return "", false, nil
	}
	base, named := strings.CutSuffix(indexPath, ".json")
	listPath := base + ".checks"
	if !r.record.Holds(pinRel) && absent(filepath.Join(r.opts.Project, pinRel)) && (!named || absent(listPath)) {
		return "", false, nil
	}
	body, err := r.record.ReadRecorded(pinRel)
	if err != nil {
		return "", true, fmt.Errorf("the pin file: %w", err)
	}
	pin := pinForm.FindSubmatch(body)
	if pin == nil {
		return "", true, fmt.Errorf("the pin file %s has another form", pinRel)
	}
	if !named {
		return "", true, fmt.Errorf("the index %s is no .json file", indexPath)
	}
	checks, err := safefs.ReadPath(listPath)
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
		want []byte
	}{{"index", index, pin[1]}, {"list of checks", checks, pin[2]}, {"wrapper", wrapper, pin[3]}} {
		if sum := sha256.Sum256(f.body); hex.EncodeToString(sum[:]) != string(f.want) {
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
