package replay

import "encoding/json"

// A class label is a claim about its case: each predicate names the content that
// makes it true. weekly-only-burst and weekly-only-burst-lift share their input
// shape with lift-off-burst and lift-on-burst, so those pairs cannot be told apart.
var parityFeature = map[string]func(Snapshot, Input) bool{
	"proceed-basic": func(s Snapshot, in Input) bool {
		return in.Lane == "native" && in.FiveHour.IsNum() && in.FiveHour.V < maxPct && in.SevenDay.IsNum() && in.SevenDay.V < maxPct && in.Age <= maxAge
	},
	"skipped-five-hour-over": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && in.FiveHour.IsNum() && in.FiveHour.V >= maxPct && Project(in) == SkippedBnk
	},
	"skipped-seven-day-over": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && in.SevenDay.IsNum() && in.SevenDay.V >= maxPct && in.FiveHour.V < maxPct && Project(in) == SkippedBnk
	},
	"stale-age": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && in.Age > maxAge && Project(in) == BankStale
	},
	"unknown-no-primary": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && !in.FiveHour.IsNum() && !in.SevenDay.IsNum()
	},
	"unknown-account-mismatch": func(_ Snapshot, in Input) bool {
		return in.AccountBad && (in.FiveHour.IsNum() || in.SevenDay.IsNum())
	},
	"lift-on-burst":  func(_ Snapshot, in Input) bool { return weeklyBurst(in) && in.Lift },
	"lift-off-burst": func(_ Snapshot, in Input) bool { return weeklyBurst(in) && !in.Lift },
	"burst-ignored-with-five-hour": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && !in.Lift && in.FiveHour.IsNum() && in.BurstBase.IsNum() && in.SevenDay.V-in.BurstBase.V > burstCap
	},
	"weekly-only": func(_ Snapshot, in Input) bool {
		return in.Lane == "native" && !in.FiveHour.IsNum() && in.SevenDay.IsNum() && !in.BurstBase.IsNum() && !in.Lift
	},
	"weekly-only-burst":        func(_ Snapshot, in Input) bool { return weeklyBurst(in) && !in.Lift },
	"weekly-only-burst-lift":   func(_ Snapshot, in Input) bool { return weeklyBurst(in) && in.Lift },
	"openrouter-unknown-empty": func(s Snapshot, in Input) bool { return in.Lane == "openrouter" && s.OrCost == "" },
	"openrouter-funded": func(_ Snapshot, in Input) bool {
		return in.Lane == "openrouter" && in.OrBalance.IsNum() && in.OrBalance.V >= orFloor
	},
	"openrouter-below-floor": func(_ Snapshot, in Input) bool {
		return in.Lane == "openrouter" && in.OrBalance.IsNum() && in.OrBalance.V < orFloor
	},
	"claudex-funded":       func(_ Snapshot, in Input) bool { return in.Lane == "claudex" && in.Claudex == "funded" },
	"claudex-spent":        func(_ Snapshot, in Input) bool { return in.Lane == "claudex" && in.Claudex == "spent" },
	"claudex-unmeasurable": func(_ Snapshot, in Input) bool { return in.Lane == "claudex" && in.Claudex == "" },
	"darwin-platform":      func(s Snapshot, _ Input) bool { return s.Platform == "darwin" },
}

func weeklyBurst(in Input) bool {
	return in.Lane == "native" && !in.FiveHour.IsNum() && in.SevenDay.IsNum() && in.BurstBase.IsNum() && in.SevenDay.V-in.BurstBase.V > burstCap
}

// goFeature holds for the Go-only classes that are not named by a single fact.
func goFeature(class string, in goInput) bool {
	switch class {
	case "zero_hold_admission":
		return in.Fact == "admit_holds" && len(in.Holds) == 0
	case "missing_window_order":
		unknown := false
		for _, w := range in.Windows {
			if w.State == "failed" {
				return in.Fact == "windows" && unknown
			}
			unknown = unknown || w.State == "unknown"
		}
		return false
	case "sum_80_01_plus_4_99_vs_85":
		return in.Fact == "sum_cp" && len(in.Parts) == 2 && in.Parts[0] == "80.01" && in.Parts[1] == "4.99" && in.Limit == "85"
	}
	return factOutcome[in.Fact] == class
}

// Mislabelled lists cases whose content lacks the feature their required class names.
func (fx *Fixtures) Mislabelled() []string {
	var bad []string
	for _, s := range fx.Parity {
		if is := parityFeature[s.Class]; is != nil && !is(s, s.input()) {
			bad = append(bad, "parity:"+s.Class)
		}
	}
	required := map[string]bool{}
	for _, c := range GoOnlyRequired {
		required[c] = true
	}
	for _, c := range fx.GoOnly {
		var in goInput
		if required[c.Class] && (json.Unmarshal(c.Input, &in) != nil || !goFeature(c.Class, in)) {
			bad = append(bad, "goonly:"+c.Class)
		}
	}
	return bad
}
