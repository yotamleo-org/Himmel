package replay

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Pinned runs the pre-cutover program on one parity snapshot.
type Pinned interface {
	Run(s Snapshot) (token, lane string, err error)
}

// requiredPins are the programs a pins file must name.
var requiredPins = []string{"scripts/lib/usage-cache-identity.sh", "scripts/lib/usage-lift.sh", "scripts/lib/usage-preflight.sh"}

// VerifyPins checks every pinned program's sha256 against repoRoot. A drifted
// or missing program fails the run.
func VerifyPins(repoRoot string, pins map[string]string) error {
	if len(pins) == 0 {
		return fmt.Errorf("replay: no pinned pre-cutover programs")
	}
	for _, rel := range requiredPins {
		if pins[rel] == "" {
			return fmt.Errorf("replay: no pin for %s", rel)
		}
	}
	if len(pins) != len(requiredPins) {
		return fmt.Errorf("replay: unexpected pin")
	}
	for _, dir := range []string{"scripts", "scripts/lib"} {
		info, err := os.Lstat(filepath.Join(repoRoot, dir))
		if err != nil {
			return err
		}
		if !info.IsDir() {
			return fmt.Errorf("%w: expected directory %s", ErrSymlink, dir)
		}
	}
	for _, rel := range requiredPins {
		p := filepath.Join(repoRoot, rel)
		li, err := os.Lstat(p)
		if err != nil {
			return fmt.Errorf("replay: pinned program %s: %w", rel, err)
		}
		if !li.Mode().IsRegular() {
			return fmt.Errorf("%w: pinned program %s is not a regular file", ErrSymlink, rel)
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		h := sha256.Sum256(b)
		if got := hex.EncodeToString(h[:]); got != pins[rel] {
			return fmt.Errorf("replay: legacy drift: %s", rel)
		}
	}
	return nil
}

const parityUUID = "00000000-0000-4000-8000-000000000001"

func accountHash(uuid string) string {
	h := sha256.Sum256([]byte(uuid))
	return hex.EncodeToString(h[:])[:16]
}

// ScriptPinned runs the pinned bank guard from a scratch copy of the repo
// scripts, through its documented seams, with a clean environment.
type ScriptPinned struct {
	repo    string // scratch copy root
	scratch string
	n       int
}

// NewScriptPinned copies the pinned program's directory into scratch.
func NewScriptPinned(repoRoot, scratch string) (*ScriptPinned, error) {
	for _, t := range []string{"bash", "jq"} {
		if _, err := exec.LookPath(t); err != nil {
			return nil, fmt.Errorf("replay: pinned run needs %s: %w", t, err)
		}
	}
	scratch, err := filepath.Abs(scratch)
	if err != nil {
		return nil, err
	}
	repo := filepath.Join(scratch, "repo")
	if err := os.MkdirAll(scratch, 0o700); err != nil {
		return nil, err
	}
	if err := os.Mkdir(repo, 0o700); err != nil {
		return nil, err
	}
	lib := filepath.Join(repo, "scripts", "lib")
	if err := os.MkdirAll(lib, 0o755); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Join(repo, "scripts", "lanes"), 0o755); err != nil {
		return nil, err
	}
	ents, err := os.ReadDir(filepath.Join(repoRoot, "scripts", "lib"))
	if err != nil {
		return nil, err
	}
	for _, e := range ents {
		n := e.Name()
		if !e.Type().IsRegular() || !(strings.HasSuffix(n, ".sh") || n == "fleet_runtime.py") {
			continue
		}
		b, err := os.ReadFile(filepath.Join(repoRoot, "scripts", "lib", n))
		if err != nil {
			return nil, err
		}
		if err := os.WriteFile(filepath.Join(lib, n), b, 0o755); err != nil {
			return nil, err
		}
	}
	return &ScriptPinned{repo: repo, scratch: scratch}, nil
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// Run implements Pinned.
func (p *ScriptPinned) Run(s Snapshot) (string, string, error) {
	p.n++
	dir := filepath.Join(p.scratch, "case-"+strconv.Itoa(p.n))
	if err := os.Mkdir(dir, 0o700); err != nil {
		return "", "", err
	}
	home := filepath.Join(dir, "home")
	if err := os.MkdirAll(filepath.Join(home, ".himmel"), 0o755); err != nil {
		return "", "", err
	}
	now := time.Now().Unix()
	clock := fmt.Sprintf("#!/bin/sh\nif [ \"$*\" = '+%%s' ]; then echo %d; else exec /bin/date \"$@\"; fi\n", now)
	if err := os.WriteFile(filepath.Join(dir, "date"), []byte(clock), 0o700); err != nil {
		return "", "", err
	}
	acct := accountHash(parityUUID)
	cacheAcct := acct
	if s.AccountBad {
		cacheAcct = "0000000000000000"
	}
	cache := map[string]any{"primaries_refreshed_at": now - s.Age, "account": cacheAcct,
		"seven_day": map[string]any{"resets_at": now + 7200}}
	if s.FiveHour != "" {
		cache["five_hour"] = map[string]any{"utilization": s.FiveHour}
	}
	if s.SevenDay != "" {
		cache["seven_day"].(map[string]any)["utilization"] = s.SevenDay
	}
	if s.Lane == "openrouter" {
		cache = map[string]any{}
	}
	files := map[string][]byte{}
	cb, _ := json.Marshal(cache)
	files["cache.json"] = cb
	cfg, _ := json.Marshal(map[string]any{"oauthAccount": map[string]any{"accountUuid": parityUUID}})
	files["claude.json"] = cfg
	if s.BurstBase != "" {
		files["usage-burst-history.tsv"] = []byte(fmt.Sprintf("%d %s\n", now-600, s.BurstBase))
	}
	if s.Lift {
		u, err := user.Current()
		if err != nil {
			return "", "", err
		}
		lb, _ := json.Marshal(map[string]any{"window": "seven_day", "until": now + 3600, "account": acct, "set_by": u.Username, "set_at": "2026-01-01T00:00:00Z"})
		files["lift.json"] = lb
	}
	status := "#!/bin/sh\n"
	if s.Claudex != "" {
		status += "echo " + shellQuote("claudex "+s.Claudex+" 5h used=10% weekly used=10%") + "\n"
	}
	files["status.sh"] = []byte(status)
	files["ps.sh"] = []byte("#!/bin/sh\nexit 0\n")
	for n, b := range files {
		mode := os.FileMode(0o600)
		if n == "status.sh" || n == "ps.sh" {
			mode = 0o755
		}
		if err := os.WriteFile(filepath.Join(dir, n), b, mode); err != nil {
			return "", "", err
		}
	}
	cost := "#!/bin/sh\necho 'balance=?:credit'\n"
	if s.OrCost != "" {
		cost = "#!/bin/sh\necho " + shellQuote("balance="+s.OrCost+":credit") + "\n"
	}
	if err := os.WriteFile(filepath.Join(p.repo, "scripts", "lanes", "openrouter-cost.sh"), []byte(cost), 0o755); err != nil {
		return "", "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", filepath.Join(p.repo, "scripts", "lib", "usage-preflight.sh"))
	cmd.Dir = dir
	cmd.Env = []string{
		"PATH=" + dir + string(os.PathListSeparator) + os.Getenv("PATH"), "HOME=" + home, "HIMMEL_POLICY_FOLLOWS_HOME=1",
		"CADENCE_USAGE_CACHE=" + filepath.Join(dir, "cache.json"),
		"CADENCE_USAGE_LEDGER=" + filepath.Join(dir, "ledger.jsonl"),
		"CADENCE_USAGE_SKIP_REFRESH=1", "CADENCE_USAGE_STATUS_CMD=" + filepath.Join(dir, "status.sh"),
		"CLAUDE_ACCOUNT_CONFIG=" + filepath.Join(dir, "claude.json"),
		"USAGE_LIFT_FILE=" + filepath.Join(dir, "lift.json"),
		"CADENCE_USAGE_LANE=" + s.Lane, "CADENCE_USAGE_WORKER=replay",
		"HIMMEL_FLEET_SLOTS=" + filepath.Join(dir, "slots"), "FLEET_PS_CMD=" + filepath.Join(dir, "ps.sh"), "FLEET_PROC=" + dir,
	}
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		return "", "", fmt.Errorf("pinned program: %w: %s", err, errb.String())
	}
	tok := strings.TrimSpace(out.String())
	if i := strings.LastIndex(tok, "\n"); i >= 0 {
		tok = tok[i+1:]
	}
	lane := "native"
	switch e := errb.String(); {
	case strings.Contains(e, "openrouter balance=") || strings.Contains(e, "openrouter effective balance"):
		lane = "openrouter"
	case strings.Contains(e, "claudex lane"):
		lane = "claudex"
	case s.Lane != "native":
		return "", "", fmt.Errorf("pinned program named no known lane for a %s case: %s", s.Lane, e)
	}
	return tok, lane, nil
}
