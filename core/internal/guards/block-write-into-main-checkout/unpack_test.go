package maincheckout

import (
	"encoding/json"
	"testing"
)

/** leftToScript: no answer in Go is right for a command that may run an archive program. */
func leftToScript(c testCase, got string) bool {
	var call struct {
		Input struct {
			Command string `json:"command"`
		} `json:"tool_input"`
	}
	return got == noAnswer && json.Unmarshal([]byte(c.In), &call) == nil && mayUnpack(call.Input.Command)
}

/** TestArchiveProgramsAreLeftToScript: no spelling of an archive program gets an answer in Go. */
func TestArchiveProgramsAreLeftToScript(t *testing.T) {
	for _, cmd := range []string{
		"tar -xf a.tar", "/usr/bin/bsdtar -x", "t\\ar -xf a", `"un""zip" a.zip`, "ls | cpio -id", "bash <<< 'unzip a.zip'", "TAR -xf a", "ta\\\nr -xf a", `$'\x74ar' -xf a`,
	} {
		if !mayUnpack(cmd) {
			t.Errorf("answered in Go: %q", cmd)
		}
	}
	for _, cmd := range []string{"git status", "ls target", "npm run start", "grep -E 'a$' f"} {
		if mayUnpack(cmd) {
			t.Errorf("handed to the script: %q", cmd)
		}
	}
}
