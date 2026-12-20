// Package probe turns provider quota responses into typed observations.
//
// It spends no quota, never opens a database and never reads telemetry (T11).
// A reading it cannot trust is returned as an unknown observation, never as 0.
package probe

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
)

//go:embed providers.json
var providersJSON []byte

// Transport names how a provider's response reaches the probe.
const (
	TransportStream = "stream"
	TransportHTTP   = "http"
)

// Provider is one row of the embedded providers.json table.
type Provider struct {
	ID        string `json:"-"`
	Bank      string `json:"bank"`
	Transport string `json:"transport"`
	URL       string `json:"url"`
	// Method is GET (the default) or POST; only a POST carries Body, as JSON.
	Method    string          `json:"method"`
	Body      json.RawMessage `json:"body"`
	TimeoutMS int             `json:"timeout_ms"`
}

// Config is the validated providers.json table.
type Config struct {
	Schema       int                 `json:"schema"`
	UtilMin      int                 `json:"utilization_min"`
	UtilMax      int                 `json:"utilization_max"`
	MaxBodyBytes int64               `json:"max_body_bytes"`
	Providers    map[string]Provider `json:"providers"`
}

const maxTimeoutMS = 60000

// LoadConfig parses and validates a providers table.
func LoadConfig(data []byte) (*Config, error) {
	var c Config
	if err := json.Unmarshal(data, &c); err != nil {
		return nil, fmt.Errorf("probe config: %w", err)
	}
	if c.Schema != 1 {
		return nil, fmt.Errorf("probe config: schema %d, want 1", c.Schema)
	}
	if c.UtilMin != 0 || c.UtilMax != 100 {
		return nil, fmt.Errorf("probe config: utilization bounds [%d,%d], want [0,100]", c.UtilMin, c.UtilMax)
	}
	if c.MaxBodyBytes <= 0 {
		return nil, fmt.Errorf("probe config: max_body_bytes must be positive")
	}
	if len(c.Providers) == 0 {
		return nil, fmt.Errorf("probe config: no providers")
	}
	for id, p := range c.Providers {
		p.ID = id
		if p.Bank == "" {
			return nil, fmt.Errorf("probe config: %s has no bank", id)
		}
		if p.TimeoutMS <= 0 || p.TimeoutMS > maxTimeoutMS {
			return nil, fmt.Errorf("probe config: %s timeout_ms %d outside 1..%d", id, p.TimeoutMS, maxTimeoutMS)
		}
		switch p.Transport {
		case TransportStream:
		case TransportHTTP:
			if p.URL == "" {
				return nil, fmt.Errorf("probe config: %s is http with no url", id)
			}
			switch p.Method {
			case "":
				p.Method = http.MethodGet
			case http.MethodGet, http.MethodPost:
			default:
				return nil, fmt.Errorf("probe config: %s method %q unsupported", id, p.Method)
			}
			if p.Method != http.MethodPost && len(p.Body) != 0 {
				return nil, fmt.Errorf("probe config: %s has a body without POST", id)
			}
		default:
			return nil, fmt.Errorf("probe config: %s transport %q unknown", id, p.Transport)
		}
		if _, ok := parsers[id]; !ok {
			return nil, fmt.Errorf("probe config: %s has no parser", id)
		}
		c.Providers[id] = p
	}
	return &c, nil
}

// Default loads the embedded table.
func Default() (*Config, error) { return LoadConfig(providersJSON) }

// IDs lists the configured provider ids, sorted.
func (c *Config) IDs() []string {
	ids := make([]string, 0, len(c.Providers))
	for id := range c.Providers {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	return ids
}
