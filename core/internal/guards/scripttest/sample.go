package scripttest

import "os"

// Sample is every 17th case, or all of them with GUARD_ALL set. Running a bash
// file for every case takes longer than go test's limit for a package.
func Sample[T any](cases []T) []T {
	if os.Getenv("GUARD_ALL") != "" {
		return cases
	}
	var kept []T
	for i := 0; i < len(cases); i += 17 {
		kept = append(kept, cases[i])
	}
	return kept
}
