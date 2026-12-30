package dispatch

import (
	"embed"
	"encoding/json"
	"fmt"

	"github.com/santhosh-tekuri/jsonschema/v6"

	"himmel/core/internal/config"
)

//go:embed schema/*.json
var schemas embed.FS

func SchemaVersions() map[string]int {
	return map[string]int{"harness": 1, "registry": 1, "index": 1, "engine": 1, "overlay": 1}
}

func Validate(raw []byte) error {
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		return err
	}
	var kind string
	var err error
	switch {
	case doc["guards"] != nil:
		kind = "registry"
		_, err = config.DecodeRegistry(raw)
	case doc["format"] != nil:
		kind = "index"
		_, err = DecodeIndex(raw)
	case doc["schema"] != nil:
		kind = "engine"
		_, err = config.DecodeEngineRecord(raw)
	case doc["version"] != nil:
		kind = "overlay"
		_, err = config.DecodeModeFile(raw)
	case doc["tool_map"] != nil:
		kind = "harness"
	default:
		return fmt.Errorf("unrecognized control document")
	}
	if err != nil {
		return err
	}
	name := "schema/" + kind + ".json"
	data, err := schemas.ReadFile(name)
	if err != nil {
		return err
	}
	var schema any
	if unmarshalErr := json.Unmarshal(data, &schema); unmarshalErr != nil {
		return unmarshalErr
	}
	c := jsonschema.NewCompiler()
	url := "urn:himmel:" + kind
	if addResourceErr := c.AddResource(url, schema); addResourceErr != nil {
		return addResourceErr
	}
	compiled, err := c.Compile(url)
	if err != nil {
		return err
	}
	return compiled.Validate(doc)
}
