package dispatch

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"slices"
	"strings"
	"time"

	"himmel/core/internal/integrity"
)

// A check that spends or says something once would lose that in the run of
// today's command after a fall-back, so the program does not start it then.
var onceAfterCall = map[string]bool{
	grantCheck: true, "auto-arm-on-subagent-cap.sh": true, "detect-dirty-primary.sh": true,
	"inject-search-tools-note.sh": true, "detect-token-in-output.sh": true,
	"claudex-inbox-hook.sh": true, "bus-deliver-hook.sh": true,
}

const (
	grantMarks = "/var/lib/himmel/afk-grants"
	// An approval lives at most one hour, so nothing is spent with an older mark.
	markCounts = 2 * time.Hour
)

var errWaiting = errors.New("approval waiting")

// onceRules refuses an index that would run such a check without its guard.
func (r *run) onceRules(members []member) error {
	afterCall := r.event == "PostToolUse" || r.event == "PostToolUseFailure"
	for _, m := range members {
		switch {
		case afterCall && onceAfterCall[m.base]:
			return fmt.Errorf("%s does something once, so it does not run after a call here", m.base)
		case m.base == grantCheck && !m.index.LookForApproval:
			return fmt.Errorf("the index names %s without look_for_approval", m.base)
		}
	}
	if slices.ContainsFunc(members, func(m member) bool { return m.index.LookForApproval }) {
		return r.lookForApproval()
	}
	return nil
}

// lookForApproval gives an error when the approval folder of the check holds a
// mark that counts, or can't be listed. It opens no mark. A mark's age is
// counted at the program's start, so a mark never stops counting during a call.
// A mark's path is put together as the check does it; a link is not followed.
func (r *run) lookForApproval() error {
	dir := grantMarks
	for _, kv := range r.env {
		if v, ok := strings.CutPrefix(kv, "AFK_GRANT_DIR="); ok {
			dir = v
		}
	}
	if dir == "" {
		dir = grantMarks
	}
	entries, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("the approval folder: %w", err)
	}
	for _, e := range entries {
		if !markName(e.Name()) {
			continue
		}
		info, err := os.Lstat(dir + "/" + e.Name())
		if err != nil {
			return errWaiting
		}
		changed, ok := integrity.ChangeTime(info)
		if !ok || r.opts.Start.Sub(time.Unix(0, changed)) < markCounts {
			return errWaiting
		}
	}
	return nil
}

// markName says whether name begins with 64 hex digits and a dot.
func markName(name string) bool {
	return len(name) > 64 && name[64] == '.' && strings.Trim(name[:64], "0123456789abcdefABCDEF") == ""
}
