package replay

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
)

// ParityRequired and GoOnlyRequired are the classes each frozen set must
// carry, read from the embedded required.json (the Go-only list is E.1's
// outcomes with no legacy input). The committed required.txt of each set must
// equal these lists, so a shortened manifest cannot hide a lost class.
var ParityRequired, GoOnlyRequired = loadRequired()

//go:embed required.json
var requiredJSON []byte

func loadRequired() (parity, goonly []string) {
	var r struct {
		Parity []string `json:"parity"`
		GoOnly []string `json:"goonly"`
	}
	if err := json.Unmarshal(requiredJSON, &r); err != nil {
		panic("replay: required.json: " + err.Error())
	}
	return r.Parity, r.GoOnly
}

// Snapshot is one parity input and its expected legacy outcome.
type Snapshot struct {
	Class       string `json:"class"`
	Lane        string `json:"lane"`
	FiveHour    string `json:"five_hour"`
	SevenDay    string `json:"seven_day"`
	Age         int64  `json:"age"`
	Lift        bool   `json:"lift"`
	BurstBase   string `json:"burst_base"`
	AccountBad  bool   `json:"account_bad"`
	Claudex     string `json:"claudex"`
	OrCost      string `json:"or_cost"`
	Platform    string `json:"platform"`
	ExpectToken string `json:"expect_token"`
	ExpectLane  string `json:"expect_lane"`
}

func (s Snapshot) input() Input {
	rd := func(v string) Reading {
		if v == "" {
			return Reading{}
		}
		return parseReading(v)
	}
	return Input{Lane: s.Lane, FiveHour: rd(s.FiveHour), SevenDay: rd(s.SevenDay), Age: s.Age, Lift: s.Lift,
		BurstBase: rd(s.BurstBase), OrBalance: parseBalance(s.OrCost), Claudex: s.Claudex, AccountBad: s.AccountBad}
}

// GoCase is one Go-only fixture with an explicit expected result.
type GoCase struct {
	Class  string          `json:"class"`
	Input  json.RawMessage `json:"input"`
	Expect string          `json:"expect"`
}

// Dispositions are the reviewed explanations the S5 PR states.
type Dispositions struct {
	CadenceMissing  map[string][]string `json:"cadence_missing_corpus"`
	EnvStations     []string            `json:"env_stations"`
	RouteMissing    map[string][]string `json:"route_missing_corpus"`
	RouteNoEligible bool                `json:"route_no_eligible_history"`
}

// Fixtures is the loaded, frozen input of a replay.
type Fixtures struct {
	Dir    string
	Parity []Snapshot
	GoOnly []GoCase
	Deltas map[string]bool
	Disp   Dispositions
	Pins   map[string]string
	Route  *RouteFixtures
}

// ErrSymlink rejects a symlinked input.
var ErrSymlink = errors.New("replay: symlinked input refused")

// checkTree rejects any symlink under dir and any non-regular file.
func checkTree(dir string) error {
	dir = filepath.Clean(dir)
	li, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if li.Mode()&fs.ModeSymlink != 0 {
		return fmt.Errorf("%w: %s", ErrSymlink, dir)
	}
	if !li.IsDir() {
		return fmt.Errorf("replay: %s is not a directory", dir)
	}
	return filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return fmt.Errorf("%w: %s", ErrSymlink, p)
		}
		if !d.IsDir() && !d.Type().IsRegular() {
			return fmt.Errorf("replay: %s is not a regular file", p)
		}
		return nil
	})
}

// treeDigest hashes every path and content under dir, for the unchanged check.
func treeDigest(dir string) (string, error) {
	h := sha256.New()
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(dir, p)
		fmt.Fprintf(h, "%s\x00", rel)
		if d.Type().IsRegular() {
			b, err := readIn(dir, rel)
			if err != nil {
				return err
			}
			fmt.Fprintf(h, "%d\x00", len(b))
			h.Write(b)
		}
		return nil
	})
	return hex.EncodeToString(h.Sum(nil)), err
}

func readIn(dir, rel string) ([]byte, error) {
	p := filepath.Join(dir, rel)
	li, err := os.Lstat(p)
	if err != nil {
		return nil, err
	}
	if li.Mode()&fs.ModeSymlink != 0 {
		return nil, fmt.Errorf("%w: %s", ErrSymlink, p)
	}
	if !li.Mode().IsRegular() {
		return nil, fmt.Errorf("replay: %s is not a regular file", p)
	}
	f, err := os.OpenFile(p, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || !os.SameFile(li, info) {
		return nil, fmt.Errorf("replay: input changed while opening %s", p)
	}
	return io.ReadAll(f)
}

func readJSON(dir, rel string, v any) error {
	b, err := readIn(dir, rel)
	if err != nil {
		return err
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return fmt.Errorf("%s: %w", rel, err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return fmt.Errorf("%s: more than one value", rel)
	}
	return nil
}

func jsonl[T any](dir, rel string) ([]T, error) {
	b, err := readIn(dir, rel)
	if err != nil {
		return nil, err
	}
	var out []T
	for i, ln := range bytes.Split(b, []byte("\n")) {
		if len(bytes.TrimSpace(ln)) == 0 {
			continue
		}
		var v T
		dec := json.NewDecoder(bytes.NewReader(ln))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&v); err != nil {
			return nil, fmt.Errorf("%s line %d: %w", rel, i+1, err)
		}
		if _, err := dec.Token(); err != io.EOF {
			return nil, fmt.Errorf("%s line %d: more than one value", rel, i+1)
		}
		out = append(out, v)
	}
	return out, nil
}

func lines(dir, rel string) ([]string, error) {
	b, err := readIn(dir, rel)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		if l = strings.TrimSpace(l); l != "" {
			out = append(out, l)
		}
	}
	return out, nil
}

func sameList(a, b []string) bool {
	x, y := append([]string(nil), a...), append([]string(nil), b...)
	sort.Strings(x)
	sort.Strings(y)
	return strings.Join(x, "\n") == strings.Join(y, "\n")
}

// LoadFixtures reads the frozen sets and validates their manifests. Run checks case coverage.
func LoadFixtures(dir string) (*Fixtures, error) {
	fx := &Fixtures{Dir: dir}
	var err error
	if fx.Parity, err = jsonl[Snapshot](dir, "parity/snapshots.jsonl"); err != nil {
		return nil, err
	}
	if fx.GoOnly, err = jsonl[GoCase](dir, "goonly/cases.jsonl"); err != nil {
		return nil, err
	}
	var approved struct {
		Approved []string `json:"approved"`
	}
	if err = readJSON(dir, "deltas.json", &approved); err != nil {
		return nil, err
	}
	fx.Deltas = map[string]bool{}
	for _, a := range approved.Approved {
		fx.Deltas[a] = true
	}
	if err = readJSON(dir, "dispositions.json", &fx.Disp); err != nil {
		return nil, err
	}
	if err = readJSON(dir, "pins.json", &fx.Pins); err != nil {
		return nil, err
	}
	if fx.Route, err = loadRoute(dir); err != nil {
		return nil, err
	}
	for _, set := range []struct {
		name string
		file string
		want []string
	}{{"parity", "parity/required.txt", ParityRequired}, {"goonly", "goonly/required.txt", GoOnlyRequired}} {
		got, err := lines(dir, set.file)
		if err != nil {
			return nil, err
		}
		if !sameList(got, set.want) {
			return nil, fmt.Errorf("replay: %s manifest %s differs from the required classes", set.name, set.file)
		}
	}
	return fx, nil
}

// MissingClasses lists required classes no fixture carries.
func (fx *Fixtures) MissingClasses() []string {
	have := map[string]bool{}
	for _, s := range fx.Parity {
		have["parity:"+s.Class] = true
	}
	for _, c := range fx.GoOnly {
		have["goonly:"+c.Class] = true
	}
	var miss []string
	for _, c := range ParityRequired {
		if !have["parity:"+c] {
			miss = append(miss, "parity:"+c)
		}
	}
	for _, c := range GoOnlyRequired {
		if !have["goonly:"+c] {
			miss = append(miss, "goonly:"+c)
		}
	}
	return miss
}

func (fx *Fixtures) parityCovers(verdict string, names []string) bool {
	have := map[string]bool{}
	for _, s := range fx.Parity {
		if s.ExpectToken == verdict && Project(s.input()) == verdict {
			have[s.Class] = true
		}
	}
	for _, n := range names {
		if !have[n] {
			return false
		}
	}
	return len(names) > 0
}

// knobExplains reports whether another CADENCE_USAGE_MAX_PCT or _MAX_AGE can turn got into recorded.
func knobExplains(in Input, recorded, got string) bool {
	if recorded == BankUnk || got == BankUnk {
		return false
	}
	if recorded == Proceed && weeklyBurst(in) && !in.Lift {
		return false
	}
	if recorded == BankStale || got == BankStale {
		return in.Age > 0
	}
	top := max(in.FiveHour.V, in.SevenDay.V)
	if got == SkippedBnk {
		return top >= maxPct
	}
	return top > 0
}

// explain names the closed-list reason a legacy mismatch is allowed to carry.
func (fx *Fixtures) explain(r cadenceRow, got string) string {
	for _, a := range fx.Disp.EnvStations {
		if a == r.account && knobExplains(r.in, r.recorded, got) {
			return "env_unrecorded"
		}
	}
	if got == Proceed && r.recorded == SkippedBnk && !r.in.FiveHour.IsNum() && r.in.SevenDay.IsNum() && r.in.SevenDay.V > burstCap && r.burstGap && !r.in.Lift {
		return "burst_history_absent"
	}
	return ""
}
