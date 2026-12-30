package blockeditlivesettings

import "testing"

/** TestFoldsAfterTheStartsTheScriptNames holds mayFold to the word starts the script lists. */
func TestFoldsAfterTheStartsTheScriptNames(t *testing.T) {
	g := &guard{}
	for _, row := range []struct {
		word string
		want bool
	}{
		{"/", true}, {"~/", true}, {"$x/", true}, {"./", true}, {"*/", true}, {"x", true}, {"a/", false},
	} {
		if got := g.mayFold("/", "()", row.word, folding{}); got != row.want {
			t.Errorf("after %q: fold %v, want %v", row.word, got, row.want)
		}
	}
}
