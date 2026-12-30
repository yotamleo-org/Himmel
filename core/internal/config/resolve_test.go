package config

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	_ "himmel/core/internal/cleangit"
)

const fixtureRegistry = `{
  "guards": [
    {"id": "hard-a", "tier": "hard", "mustRun": true, "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "hard-a.sh"},
    {"id": "wf-on", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "wf-on.sh"},
    {"id": "wf-off", "tier": "workflow", "defaultMode": "off", "allowedModes": ["enforce", "warn", "off"], "script": "wf-off.sh", "legacyKey": "legacy_off"},
    {"id": "wf-shared-1", "tier": "workflow", "defaultMode": "off", "allowedModes": ["enforce", "warn", "off"], "script": "s1.sh", "legacyKey": "shared"},
    {"id": "wf-shared-2", "tier": "workflow", "defaultMode": "warn", "allowedModes": ["enforce", "warn", "off"], "script": "s2.sh", "legacyKey": "shared"},
    {"id": "wf-narrow", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "off"], "script": "n.sh"}
  ],
  "limits": {
    "fleetCap": {"type": "integer", "default": 4, "zeroDisables": false},
    "worktreeCeiling": {"type": "integer", "default": 100, "zeroDisables": true},
    "usageCap": {"type": "integer", "default": 90, "zeroDisables": false, "max": 100},
    "floorMin": {"type": "integer", "default": 10, "zeroDisables": false, "direction": "higher"},
    "nested.depth": {"type": "integer", "default": 2, "zeroDisables": false},
    "broken": {"type": "integer", "default": -1}
  }
}`

func resolver(t *testing.T, cfg map[string]any, project string, engine, overlay map[string]string) *Resolver {
	t.Helper()
	reg, err := DecodeRegistry([]byte(fixtureRegistry))
	if err != nil {
		t.Fatal(err)
	}
	in := Inputs{Registry: reg, Config: cfg, ProjectConf: project}
	if engine != nil {
		in.Engine = &EngineRecord{Schema: 1, Modes: engine}
	}
	if overlay != nil {
		in.Overlay = &ModeFile{Version: 1, Modes: overlay}
	}
	if in.Config == nil {
		in.Config = map[string]any{}
	}
	return NewResolver(in)
}

func policy(guards, workflow map[string]any) map[string]any {
	p := map[string]any{}
	if guards != nil {
		p["guards"] = guards
	}
	if workflow != nil {
		p["workflowGuards"] = workflow
	}
	return map[string]any{"policy": p}
}

func TestGuardModes(t *testing.T) {
	cases := []struct {
		name    string
		cfg     map[string]any
		project string
		engine  map[string]string
		overlay map[string]string
		guard   string
		want    Mode
	}{
		{"unknown guard", nil, "", nil, nil, "nope", Mode{"enforce", LayerError}},
		{"hard default", nil, "", nil, nil, "hard-a", Mode{"enforce", LayerDefault}},
		{"operator cannot lower a hard guard", policy(map[string]any{"hard-a": "off"}, nil), "", nil, nil, "hard-a", Mode{"enforce", LayerDefault}},
		{"engine cannot lower a hard guard", nil, "", map[string]string{"hard-a": "off"}, nil, "hard-a", Mode{"enforce", LayerDefault}},
		{"overlay cannot lower a hard guard", nil, "", nil, map[string]string{"hard-a": "off"}, "hard-a", Mode{"enforce", LayerDefault}},
		{"project cannot lower a hard guard", nil, "policy.guards.hard-a=off", nil, nil, "hard-a", Mode{"enforce", LayerDefault}},
		{"workflow default", nil, "", nil, nil, "wf-on", Mode{"enforce", LayerDefault}},
		{"operator lowers workflow", policy(map[string]any{"wf-on": "off"}, nil), "", nil, nil, "wf-on", Mode{"off", LayerOperator}},
		{"operator value outside allowedModes", policy(map[string]any{"wf-narrow": "warn"}, nil), "", nil, nil, "wf-narrow", Mode{"enforce", LayerError}},
		{"operator non-string", policy(map[string]any{"wf-on": 1.0}, nil), "", nil, nil, "wf-on", Mode{"enforce", LayerError}},
		{"project raises", policy(map[string]any{"wf-on": "off"}, nil), "policy.guards.wf-on = warn # why", nil, nil, "wf-on", Mode{"warn", LayerProject}},
		{"project cannot lower", nil, "policy.guards.wf-on='off'", nil, nil, "wf-on", Mode{"enforce", LayerDefault}},
		{"project raise outside allowedModes", policy(map[string]any{"wf-narrow": "off"}, nil), "policy.guards.wf-narrow=warn", nil, nil, "wf-narrow", Mode{"off", LayerOperator}},
		{"legacy true", policy(nil, map[string]any{"legacy_off": true}), "", nil, nil, "wf-off", Mode{"enforce", LayerLegacy}},
		{"legacy by key", policy(nil, map[string]any{"legacy_off": true}), "", nil, nil, "legacy_off", Mode{"enforce", LayerLegacy}},
		{"legacy false", policy(nil, map[string]any{"legacy_off": false}), "", nil, nil, "wf-off", Mode{"off", LayerDefault}},
		{"shared legacy key takes the highest", nil, "", nil, nil, "shared", Mode{"warn", LayerDefault}},
		{"engine lowers workflow", nil, "", map[string]string{"wf-on": "warn"}, nil, "wf-on", Mode{"warn", LayerEngine}},
		{"engine value outside allowedModes", nil, "", map[string]string{"wf-narrow": "warn"}, nil, "wf-narrow", Mode{"enforce", LayerError}},
		{"overlay raises over engine", nil, "", map[string]string{"wf-on": "off"}, map[string]string{"wf-on": "warn"}, "wf-on", Mode{"warn", LayerOverlay}},
		{"overlay cannot lower", nil, "", nil, map[string]string{"wf-on": "off"}, "wf-on", Mode{"enforce", LayerDefault}},
		{"project then overlay", nil, "policy.guards.wf-off=warn", nil, map[string]string{"wf-off": "enforce"}, "wf-off", Mode{"enforce", LayerOverlay}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := resolver(t, c.cfg, c.project, c.engine, c.overlay).Guard(c.guard); got != c.want {
				t.Errorf("got %+v, want %+v", got, c.want)
			}
		})
	}
}

func TestIgnoredLowering(t *testing.T) {
	r := resolver(t, nil, "", nil, map[string]string{"wf-on": "off", "hard-a": "off"})
	r.Guard("wf-on")
	r.Guard("hard-a")
	ig := r.All().Ignored
	if len(ig) != 1 || ig[0].Guard != "wf-on" || ig[0].Layer != LayerOverlay {
		t.Errorf("ignored %+v", ig)
	}
}

func TestLegacyEnabled(t *testing.T) {
	r := resolver(t, nil, "", nil, nil)
	r.in.LegacyEnabled = true
	if got := r.Guard("wf-off"); got != (Mode{"enforce", LayerBehaviorDir}) {
		t.Errorf("got %+v", got)
	}
}

func TestBadInputsResolveToEnforce(t *testing.T) {
	r := resolver(t, nil, "", nil, nil)
	r.in.ConfigErr = errors.New("bad")
	if got := r.Guard("wf-off"); got != (Mode{"enforce", LayerError}) {
		t.Errorf("config error: %+v", got)
	}
	if got := r.Guard("hard-a"); got != (Mode{"enforce", LayerDefault}) {
		t.Errorf("hard under config error: %+v", got)
	}
	r = resolver(t, nil, "", nil, nil)
	r.in.ProjectErr = errors.New("bad")
	if got := r.Guard("wf-off"); got != (Mode{"enforce", LayerError}) {
		t.Errorf("project error: %+v", got)
	}
}

func TestLimits(t *testing.T) {
	limits := func(m map[string]any) map[string]any {
		return map[string]any{"policy": map[string]any{"limits": m}}
	}
	cases := []struct {
		name    string
		cfg     map[string]any
		project string
		limit   string
		want    Limit
		err     bool
	}{
		{"default", nil, "", "fleetCap", Limit{4, LayerDefault}, false},
		{"operator", limits(map[string]any{"fleetCap": 6.0}), "", "fleetCap", Limit{6, LayerLimits}, false},
		{"operator invalid", limits(map[string]any{"fleetCap": 0.0}), "", "fleetCap", Limit{4, LayerDefault}, false},
		{"operator fraction", limits(map[string]any{"fleetCap": 2.5}), "", "fleetCap", Limit{4, LayerDefault}, false},
		{"operator over max", limits(map[string]any{"usageCap": 101.0}), "", "usageCap", Limit{90, LayerDefault}, false},
		{"operator zero disables", limits(map[string]any{"worktreeCeiling": 0.0}), "", "worktreeCeiling", Limit{0, LayerLimits}, false},
		{"project lowers", nil, "policy.limits.fleetCap=2", "fleetCap", Limit{2, LayerProject}, false},
		{"project cannot raise", nil, "policy.limits.fleetCap=9", "fleetCap", Limit{4, LayerDefault}, false},
		{"project under a disabled ceiling", limits(map[string]any{"worktreeCeiling": 0.0}), "policy.limits.worktreeCeiling=50", "worktreeCeiling", Limit{50, LayerProject}, false},
		{"project not digits", nil, "policy.limits.fleetCap=-1", "fleetCap", Limit{4, LayerDefault}, false},
		{"project zero", nil, "policy.limits.worktreeCeiling=0", "worktreeCeiling", Limit{100, LayerDefault}, false},
		{"higher direction raises", nil, "policy.limits.floorMin=20", "floorMin", Limit{20, LayerProject}, false},
		{"higher direction cannot lower", nil, "policy.limits.floorMin=5", "floorMin", Limit{10, LayerDefault}, false},
		{"nested", limits(map[string]any{"nested": map[string]any{"depth": 3.0}}), "", "nested.depth", Limit{3, LayerLimits}, false},
		{"unknown", nil, "", "nope", Limit{}, true},
		{"broken schema", nil, "", "broken", Limit{}, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := resolver(t, c.cfg, c.project, nil, nil).Limit(c.limit)
			if (err != nil) != c.err || got != c.want {
				t.Errorf("got %+v err %v, want %+v err=%v", got, err, c.want, c.err)
			}
		})
	}
	r := resolver(t, nil, "", nil, nil)
	r.in.ConfigErr = errors.New("bad")
	if _, err := r.Limit("fleetCap"); err == nil {
		t.Error("a bad config must fail a limit")
	}
}

func TestAll(t *testing.T) {
	all := resolver(t, nil, "", nil, map[string]string{"wf-on": "off"}).All()
	if len(all.Guards) != 6 || all.Guards["hard-a"].Value != ModeEnforce {
		t.Errorf("guards %+v", all.Guards)
	}
	if _, ok := all.Limits["broken"]; ok || len(all.Limits) != 5 {
		t.Errorf("limits %+v", all.Limits)
	}
	if len(all.Ignored) != 1 {
		t.Errorf("ignored %+v", all.Ignored)
	}
}

func TestProjectValue(t *testing.T) {
	text := "# c\nother=1\n key = \"quoted value\"  # note\nkey=second\nbare=  x#y\nmixed='a\"\n"
	cases := map[string][2]string{
		"key":   {"quoted value", "1"},
		"bare":  {"x#y", "1"},
		"mixed": {"'a\"", "1"},
		"none":  {"", ""},
	}
	for key, want := range cases {
		got, ok := projectValue(text, key)
		if got != want[0] || ok != (want[1] == "1") {
			t.Errorf("%s: got %q %v", key, got, ok)
		}
	}
}

func TestDecodeErrors(t *testing.T) {
	for _, raw := range []string{`[]`, `{"guards": null}`, `{"guards": [{"tier": "hard"}]}`, `{`} {
		if _, err := DecodeRegistry([]byte(raw)); err == nil {
			t.Errorf("%s: decoded", raw)
		}
	}
	for _, raw := range []string{`{"version": 2}`, `{"modes": []}`, `x`} {
		if _, err := DecodeModeFile([]byte(raw)); err == nil {
			t.Errorf("%s: decoded", raw)
		}
	}
}

func write(t *testing.T, path, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestLoad(t *testing.T) {
	dir := t.TempDir()
	reg := filepath.Join(dir, "reg", "guards.json")
	write(t, reg, fixtureRegistry)
	cfg := filepath.Join(dir, "home", "config.json")
	write(t, cfg, `{"policy": {"guards": {"wf-on": "off"}}}`)
	eng := filepath.Join(dir, "engine.json")
	write(t, eng, `{"schema":1,"id":"test","scope":"project-local","activated":true,"modes":{"wf-off":"warn"}}`)
	project := filepath.Join(dir, "proj")
	if err := os.MkdirAll(project, 0o755); err != nil {
		t.Fatal(err)
	}
	r, err := Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: cfg, EnginePath: eng})
	if err != nil {
		t.Fatal(err)
	}
	if got := r.Guard("wf-on"); got != (Mode{"enforce", LayerDefault}) {
		t.Errorf("wf-on %+v", got)
	}
	if got := r.Guard("wf-off"); got != (Mode{"warn", LayerEngine}) {
		t.Errorf("wf-off %+v", got)
	}

	if _, loadErr := Load(LoadOptions{Project: project, RegistryPath: filepath.Join(dir, "none.json")}); loadErr == nil {
		t.Error("a missing registry must fail")
	}
	bad := filepath.Join(dir, "bad.json")
	write(t, bad, `{"version": 9}`)
	if _, loadErr := Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: cfg, OverlayPath: bad}); loadErr == nil {
		t.Error("an overlay of an unknown version must fail")
	}
	if _, loadErr := Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: cfg, EnginePath: filepath.Join(dir, "gone")}); loadErr == nil {
		t.Error("a missing engine record named on the command line must fail")
	}

	link := filepath.Join(dir, "home", "link.json")
	if symlinkErr := os.Symlink(cfg, link); symlinkErr != nil {
		t.Fatal(symlinkErr)
	}
	r, err = Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: link})
	if err != nil {
		t.Fatal(err)
	}
	if got := r.Guard("wf-on"); got != (Mode{"enforce", LayerError}) {
		t.Errorf("a symlinked config must not be read: %+v", got)
	}
	write(t, cfg, `{"policy": 3}`)
	r, _ = Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: cfg})
	if got := r.Guard("wf-on"); got != (Mode{"enforce", LayerError}) {
		t.Errorf("a non-object policy: %+v", got)
	}
	r, _ = Load(LoadOptions{Project: project, RegistryPath: reg, ConfigPath: filepath.Join(dir, "absent", "config.json")})
	if got := r.Guard("wf-on"); got != (Mode{"enforce", LayerDefault}) {
		t.Errorf("a missing config is empty: %+v", got)
	}
}

func TestLoadProjectConfFromPrimaryCheckout(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("git not on PATH")
	}
	dir := t.TempDir()
	reg := filepath.Join(dir, "guards.json")
	write(t, reg, fixtureRegistry)
	repo := filepath.Join(dir, "repo")
	if out, err := exec.Command("git", "init", "-q", repo).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	write(t, filepath.Join(repo, ".himmel", "project.conf"), "policy.guards.wf-off=enforce\n")
	sub := filepath.Join(repo, "sub")
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatal(err)
	}
	r, err := Load(LoadOptions{Project: sub, RegistryPath: reg, ConfigPath: filepath.Join(dir, "none.json")})
	if err != nil {
		t.Fatal(err)
	}
	if got := r.Guard("wf-off"); got != (Mode{"enforce", LayerProject}) {
		t.Errorf("got %+v", got)
	}
}

func TestOverlayActivatesWithoutDeadline(t *testing.T) {
	repo := t.TempDir()
	if out, err := exec.Command("git", "init", "-q", repo).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	write(t, filepath.Join(repo, ".himmel", "project.conf"), "activated=true\n")
	if out, err := exec.Command("git", "-C", repo, "add", ".himmel/project.conf").CombinedOutput(); err != nil {
		t.Fatalf("git add: %v %s", err, out)
	}
	if active, err := OverlayActivates(repo, time.Time{}); err != nil || !active {
		t.Fatalf("tracked overlay: active=%v err=%v", active, err)
	}
}

func TestByScriptAndID(t *testing.T) {
	reg, _ := DecodeRegistry([]byte(fixtureRegistry))
	if g, ok := reg.ByScript("wf-on.sh"); !ok || g.ID != "wf-on" {
		t.Error("ByScript")
	}
	if _, ok := reg.ByScript("x.sh"); ok {
		t.Error("ByScript miss")
	}
	if g, ok := reg.ByID("hard-a"); !ok || !g.MustRun {
		t.Error("ByID")
	}
	if _, ok := reg.ByID("x"); ok {
		t.Error("ByID miss")
	}
}

func TestActivatedRaisesAndRepeatability(t *testing.T) {
	r := resolver(t, policy(map[string]any{"wf-on": "enforce"}, nil), "", map[string]string{"wf-on": "off"}, map[string]string{"wf-on": "warn"})
	if r.Guard("wf-on") != (Mode{ModeEnforce, LayerOperator}) {
		t.Fatal("engine lowered operator")
	}
	before := r.All()
	r.Guard("wf-on")
	if !reflect.DeepEqual(before, r.All()) || len(before.Ignored) != 1 {
		t.Fatal("diagnostics changed on read")
	}
	for _, val := range []string{"warn", "bad"} {
		r = resolver(t, nil, "", map[string]string{"wf-narrow": "off"}, map[string]string{"wf-narrow": val})
		if r.Guard("wf-narrow") != (Mode{ModeEnforce, LayerError}) {
			t.Fatal("invalid raise")
		}
	}
	if _, err := DecodeModeFile([]byte(`{"version":1}]`)); err == nil {
		t.Fatal("trailing delimiter")
	}
	for _, bad := range []string{strings.Replace(fixtureRegistry, "wf-on", "wf-off", 1), strings.Replace(fixtureRegistry, "workflow", "bad", 1), strings.Replace(fixtureRegistry, `"limits": {`, `"limits": {"x":null,`, 1)} {
		if _, err := DecodeRegistry([]byte(bad)); err == nil {
			t.Fatal("unsafe registry")
		}
	}
}
