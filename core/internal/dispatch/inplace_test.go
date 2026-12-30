package dispatch

import (
	"strings"
	"testing"
)

func TestGuardReachesFilesByItsOwnLocation(t *testing.T) {
	f := newFixture(t)
	// The path is assembled so that no static scan of the guard can list it.
	f.write("scripts/hooks/root.sh", `root=$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd); name=helper; bash "$root/scripts/lib/$name.sh"`)
	f.write("scripts/lib/helper.sh", "echo helper-ran >&2; exit 2\n")
	d := f.dispatch(f.opts("claude", "PreToolUse", "root.sh"), bashCall("ls"))
	if !d.Deny || !strings.Contains(d.Stderr, "helper-ran") {
		t.Fatal(d.Stderr)
	}
}

func TestVerifiedFileReplacedDuringRunRefuses(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/swap.sh", `. "${BASH_SOURCE[0]%/*}/lib/swapped.sh"; echo "exit 0" >"${BASH_SOURCE[0]%/*}/lib/swapped.sh"`)
	f.write("scripts/hooks/lib/swapped.sh", "true\n")
	d := f.dispatch(f.opts("claude", "PreToolUse", "swap.sh"), bashCall("ls"))
	if !d.Deny || !strings.Contains(d.Stderr, "changed while the guard ran") {
		t.Fatal(d.Stderr)
	}
}
