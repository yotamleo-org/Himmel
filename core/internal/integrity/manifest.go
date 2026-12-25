package integrity

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"path/filepath"

	"himmel/core/internal/safefs"
)

func sha256sum(body []byte) string {
	digest := sha256.Sum256(body)
	return hex.EncodeToString(digest[:])
}

// Release trees have no Git database. Only the installed runtime's manifest
// may name files, including the project index outside the runtime directory.
func (c *Checker) manifestPins() (map[string]string, error) {
	raw, err := safefs.ReadFile(c.Project, "manifest.json")
	if err != nil {
		return nil, err
	}
	var manifest struct {
		Files map[string]string `json:"files"`
	}
	if parseErr := json.Unmarshal(raw, &manifest); parseErr != nil {
		return nil, parseErr
	}
	if len(manifest.Files) == 0 {
		return nil, errors.New("empty release manifest")
	}
	for name, digest := range manifest.Files {
		sum, decodeErr := hex.DecodeString(digest)
		if decodeErr != nil || len(sum) != sha256.Size || !filepath.IsLocal(name) || filepath.Clean(name) != name {
			return nil, errors.New("invalid release manifest")
		}
	}
	return manifest.Files, nil
}

func (c *Checker) ReadProjectIndex(base, id string) ([]byte, Verdict) {
	rel := filepath.Join("projects", id, "index.json")
	r, err := c.current()
	if err != nil || r == nil || !r.Release || r.Pins[rel] == "" {
		return nil, deny(rel, missingRecord+"unbound project index")
	}
	body, readErr := safefs.ReadPath(filepath.Join(base, rel))
	if readErr != nil || sha256sum(body) != r.Pins[rel] {
		return nil, deny(rel, "project index differs from the release manifest")
	}
	return body, Verdict{OK: true}
}
