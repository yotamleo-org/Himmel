package config

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/user"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"himmel/core/internal/safefs"
)

const (
	LayerError       = "error"
	LayerDefault     = "registry-default"
	LayerProject     = "project.conf"
	LayerOperator    = "config.json:policy.guards"
	LayerLegacy      = "config.json:workflowGuards"
	LayerBehaviorDir = "behaviour-dir"
	LayerLimits      = "config.json:policy.limits"
	LayerEngine      = "engine-record"
	LayerOverlay     = "overlay"
)

type Mode struct {
	Value string `json:"value"`
	Layer string `json:"layer"`
}

type Limit struct {
	Value int64  `json:"value"`
	Layer string `json:"layer"`
}

type Ignored struct {
	Guard  string `json:"guard"`
	Layer  string `json:"layer"`
	Value  string `json:"value"`
	Reason string `json:"reason"`
}

type ModeFile struct {
	Version int               `json:"version"`
	Modes   map[string]string `json:"modes"`
}

func StrictDecode(data []byte, v any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return err
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		return errors.New("data after the document")
	}
	return nil
}

func DecodeModeFile(data []byte) (*ModeFile, error) {
	var m ModeFile
	if err := StrictDecode(data, &m); err != nil {
		return nil, err
	}
	if m.Modes == nil {
		return nil, errors.New("missing modes")
	}
	if m.Version != 1 {
		return nil, fmt.Errorf("unknown format version %d", m.Version)
	}
	return &m, nil
}

// EngineRecord is ~/.himmel/projects/<id>/policy.json, schema 1: activation,
// the module set and every lowering, written only by the config engine.
type EngineRecord struct {
	Schema        int               `json:"schema"`
	ID            string            `json:"id"`
	Paths         []string          `json:"paths"`
	Scope         string            `json:"scope"`
	Activated     *bool             `json:"activated"`
	Modules       map[string]*bool  `json:"modules"`
	Modes         map[string]string `json:"modes"`
	Gate          json.RawMessage   `json:"gate,omitempty"`
	Tracker       json.RawMessage   `json:"tracker,omitempty"`
	Forge         json.RawMessage   `json:"forge,omitempty"`
	PluginChoices json.RawMessage   `json:"pluginChoices,omitempty"`
	Lowerings     json.RawMessage   `json:"lowerings,omitempty"`
	Chief         json.RawMessage   `json:"chief,omitempty"`
}

func DecodeEngineRecord(data []byte) (*EngineRecord, error) {
	var e EngineRecord
	if err := StrictDecode(data, &e); err != nil {
		return nil, err
	}
	switch {
	case e.Schema != 1:
		return nil, fmt.Errorf("unknown schema %d", e.Schema)
	case e.ID == "" || e.Activated == nil:
		return nil, errors.New("id and activated are required")
	case e.Scope != "project-local" && e.Scope != "project-shared":
		return nil, fmt.Errorf("unknown scope %q", e.Scope)
	}
	for name, enabled := range e.Modules {
		if enabled == nil || name == "" {
			return nil, fmt.Errorf("invalid module %q", name)
		}
	}
	for g, v := range e.Modes {
		if rank(v) < 0 {
			return nil, fmt.Errorf("mode %q for %s is not a mode", v, g)
		}
	}
	return &e, nil
}

type Inputs struct {
	Registry      *Registry
	Config        map[string]any
	ConfigErr     error
	ProjectConf   string
	ProjectErr    error
	Engine        *EngineRecord
	Overlay       *ModeFile
	LegacyEnabled bool
	// OptIns are the workflow switches the behaviour directory sets to true.
	OptIns map[string]bool
}

type Resolver struct {
	in Inputs
}

func NewResolver(in Inputs) *Resolver {
	return &Resolver{in: in}
}

func (r *Resolver) GuardByScript(name string) (Guard, bool) { return r.in.Registry.ByScript(name) }

func (r *Resolver) GuardByID(id string) (Guard, bool) { return r.in.Registry.ByID(id) }

// A module switch covers workflow guards only; the caller runs hard guards
// regardless. An explicit project enable can raise a disabled module.
func (r *Resolver) ModuleOn(module string) bool {
	if module == "" || r.in.Engine == nil {
		return true
	}
	on, set := r.in.Engine.Modules[module]
	if !set || *on {
		return true
	}
	v, _ := projectValue(r.in.ProjectConf, "modules."+module)
	return v == "true"
}

func (r *Resolver) policy() map[string]any {
	p, _ := r.in.Config["policy"].(map[string]any)
	return p
}

func member(v any, key string) any {
	if m, ok := v.(map[string]any); ok {
		return m[key]
	}
	return nil
}

func (r *Resolver) Guard(key string) Mode {
	m, _ := r.guard(key)
	return m
}

func (r *Resolver) guard(key string) (Mode, []Ignored) {
	var matches []Guard
	for i := range r.in.Registry.Guards {
		if g := &r.in.Registry.Guards[i]; g.ID == key || (g.LegacyKey != "" && g.LegacyKey == key) {
			matches = append(matches, *g)
		}
	}
	if len(matches) == 0 {
		return Mode{ModeEnforce, LayerError}, nil
	}
	for i := range matches {
		if matches[i].Tier != TierWorkflow {
			return Mode{ModeEnforce, LayerDefault}, nil
		}
	}
	if r.in.ConfigErr != nil || r.in.ProjectErr != nil {
		return Mode{ModeEnforce, LayerError}, nil
	}
	var ignored []Ignored
	best := r.resolveGuard(matches[0], &ignored)
	for i := range matches[1:] {
		g := matches[i+1]
		if m := r.resolveGuard(g, &ignored); rank(m.Value) > rank(best.Value) {
			best = m
		}
	}
	return best, ignored
}

// Only v1 lets the operator lower a default. With an engine record,
// the engine sets the base and every other layer can only raise it.
func (r *Resolver) resolveGuard(g Guard, ignored *[]Ignored) Mode {
	var cur Mode
	if r.in.Engine != nil {
		v, set := r.in.Engine.Modes[g.ID]
		cur = Mode{v, LayerEngine}
		if !set {
			cur = Mode{g.DefaultMode, LayerDefault}
		}
		if !g.allows(cur.Value) {
			return Mode{ModeEnforce, LayerError}
		}
		op := r.operatorMode(g)
		switch op.Layer {
		case LayerError:
			return op
		case LayerDefault:
		default:
			cur = raise(g, cur, op.Value, op.Layer, ignored)
		}
	} else if cur = r.operatorMode(g); cur.Layer == LayerError {
		return cur
	}
	if v, ok := projectValue(r.in.ProjectConf, "policy.guards."+g.ID); ok && (r.in.Engine != nil || g.allows(v)) {
		cur = raise(g, cur, v, LayerProject, ignored)
	}
	if r.in.Overlay != nil {
		if v, ok := r.in.Overlay.Modes[g.ID]; ok {
			cur = raise(g, cur, v, LayerOverlay, ignored)
		}
	}
	return cur
}

// Ignore lowerings. An invalid raise forces enforcement.
func raise(g Guard, cur Mode, v, layer string, ignored *[]Ignored) Mode {
	switch {
	case rank(v) < 0:
		return Mode{ModeEnforce, LayerError}
	case rank(v) > rank(cur.Value) && g.allows(v):
		return Mode{v, layer}
	case rank(v) > rank(cur.Value):
		return Mode{ModeEnforce, LayerError}
	case v != cur.Value:
		*ignored = append(*ignored, Ignored{g.ID, layer, v, "a raise-only layer cannot lower a mode"})
	}
	return cur
}

func (r *Resolver) operatorMode(g Guard) Mode {
	p := r.policy()
	var legacy any
	if g.LegacyKey != "" {
		legacy = member(p["workflowGuards"], g.LegacyKey)
	}
	optIn := legacy == true || (legacy == nil && g.LegacyKey != "" && (r.in.LegacyEnabled || r.in.OptIns[g.LegacyKey]))
	set := member(p["guards"], g.ID)
	value := set
	if value == nil {
		if optIn {
			value = ModeEnforce
		} else {
			value = g.DefaultMode
		}
	}
	if rank(value) < 0 || !g.allows(value) {
		return Mode{ModeEnforce, LayerError}
	}
	s, _ := value.(string)
	switch {
	case set != nil:
		return Mode{s, LayerOperator}
	case optIn && legacy == true:
		return Mode{s, LayerLegacy}
	case optIn:
		return Mode{s, LayerBehaviorDir}
	}
	return Mode{s, LayerDefault}
}

var digits = regexp.MustCompile(`^\d+$`)

// The operator sets the ceiling. Project limits can only tighten it.
func (r *Resolver) Limit(name string) (Limit, error) {
	spec, ok := r.in.Registry.Limits[name]
	if !ok {
		return Limit{}, errors.New("unknown policy limit")
	}
	direction := spec.Direction
	if direction == "" {
		direction = "lower"
	}
	if spec.Type != "integer" || !limitValid(spec, spec.Default) || (direction != "lower" && direction != "higher") {
		return Limit{}, errors.New("invalid policy limit schema")
	}
	if r.in.ConfigErr != nil {
		return Limit{}, r.in.ConfigErr
	}
	n := member(r.policy(), "limits")
	for part := range strings.SplitSeq(name, ".") {
		n = member(n, part)
	}
	operator := limitValid(spec, n)
	ceiling, _ := safeInteger(spec.Default)
	if operator {
		ceiling, _ = safeInteger(n)
	}
	if r.in.ProjectErr != nil {
		return Limit{}, r.in.ProjectErr
	}
	raw, _ := projectValue(r.in.ProjectConf, "policy.limits."+name)
	if digits.MatchString(raw) {
		project, err := strconv.ParseFloat(raw, 64)
		stricter := project < ceiling || ceiling == 0
		if direction == "higher" {
			stricter = project > ceiling
		}
		if err == nil && limitValid(spec, project) && project > 0 && stricter {
			return Limit{int64(project), LayerProject}, nil
		}
	}
	if operator {
		return Limit{int64(ceiling), LayerLimits}, nil
	}
	return Limit{int64(ceiling), LayerDefault}, nil
}

type Resolution struct {
	Guards  map[string]Mode  `json:"guards"`
	Limits  map[string]Limit `json:"limits"`
	Ignored []Ignored        `json:"ignored"`
}

// Unresolvable limits are omitted so guard modes remain available.
func (r *Resolver) All() Resolution {
	out := Resolution{Guards: map[string]Mode{}, Limits: map[string]Limit{}, Ignored: []Ignored{}}
	for i := range r.in.Registry.Guards {
		id := r.in.Registry.Guards[i].ID
		m, ignored := r.guard(id)
		out.Guards[id] = m
		out.Ignored = append(out.Ignored, ignored...)
	}
	names := make([]string, 0, len(r.in.Registry.Limits))
	for name := range r.in.Registry.Limits {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if l, err := r.Limit(name); err == nil {
			out.Limits[name] = l
		}
	}
	return out
}

// Account policy follows the login home even when HOME changes.
func PolicyConfigPath() (string, error) {
	u, err := user.LookupId(strconv.Itoa(os.Getuid()))
	if err != nil || u.HomeDir == "" {
		return "", errors.New("missing policy home")
	}
	return filepath.Join(u.HomeDir, ".himmel", "config.json"), nil
}

type LoadOptions struct {
	Project      string
	RegistryPath string
	// RegistryBytes, when set, are the registry's verified bytes; RegistryPath
	// is then only named in errors.
	RegistryBytes []byte
	ConfigPath    string
	EnginePath    string
	Engine        *EngineRecord
	OverlayPath   string
	LegacyEnabled bool
	// BehaviourDir is HIMMEL_CONFIG_DIR. It can only switch workflow guards on.
	BehaviourDir string
	Deadline     time.Time
}

// Load reads every input. A registry, engine record or overlay that fails its
// typed decode is an error; a bad operator config or project.conf is carried
// so the workflow guards resolve to enforce with layer error.
func Load(o LoadOptions) (*Resolver, error) {
	regPath := o.RegistryPath
	if regPath == "" {
		regPath = filepath.Join(o.Project, "scripts", "guardrails", "guards.json")
	}
	raw := o.RegistryBytes
	if raw == nil {
		var err error
		if raw, err = readPolicyFile(filepath.Dir(regPath), filepath.Base(regPath)); err == nil && raw == nil {
			err = fmt.Errorf("%s: missing", regPath)
		}
		if err != nil {
			return nil, err
		}
	}
	reg, err := DecodeRegistry(raw)
	if err != nil {
		return nil, err
	}
	in := Inputs{Registry: reg, LegacyEnabled: o.LegacyEnabled, OptIns: optIns(o.BehaviourDir), Engine: o.Engine}
	if o.EnginePath != "" {
		body, readPathErr := safefs.ReadPath(o.EnginePath)
		if readPathErr != nil {
			return nil, fmt.Errorf("engine record: %w", readPathErr)
		}
		if in.Engine, err = DecodeEngineRecord(body); err != nil {
			return nil, fmt.Errorf("engine record %s: %w", o.EnginePath, err)
		}
	}
	if o.OverlayPath != "" {
		body, readPathErr := safefs.ReadPath(o.OverlayPath)
		if readPathErr != nil {
			return nil, fmt.Errorf("overlay: %w", readPathErr)
		}
		if in.Overlay, err = DecodeModeFile(body); err != nil {
			return nil, fmt.Errorf("overlay %s: %w", o.OverlayPath, err)
		}
	}
	cfgPath := o.ConfigPath
	if cfgPath == "" {
		if cfgPath, err = PolicyConfigPath(); err != nil {
			in.ConfigErr = err
		}
	}
	if in.ConfigErr == nil {
		in.Config, in.ConfigErr = operatorConfig(cfgPath)
	}
	in.ProjectConf, in.ProjectErr = projectConf(o.Project, o.Deadline)
	return NewResolver(in), nil
}
