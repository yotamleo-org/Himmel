package replay

import "fmt"

// Admitter is the decision engine seam. The Go route engine is not linked
// behind it; ReferenceAdmitter is the offline reference.
type Admitter interface {
	// Admit returns the full admission token for an input whose legacy
	// projection is legacy, and a reason code when it differs.
	Admit(in Input, legacy string) (token, reason string)
}

// ReferenceAdmitter is the offline reference: no store, no clock, no holds.
type ReferenceAdmitter struct{}

// estimateSeedPts is the 200 cp five-hour seed estimate, in points.
const estimateSeedPts = 2.0

// deltaTokens holds, per reason code, the token an admission may give for a legacy token.
var deltaTokens = map[string]map[string]string{
	"token_map": {BankStale: "NO-LAUNCH", BankUnk: "NO-LAUNCH"},
	"estimate":  {Proceed: SkippedBnk},
}

// admissionFault says what is wrong with an admission, or nothing.
func (fx *Fixtures) admissionFault(in Input, legacy, tok, code string) string {
	switch {
	case code == "" && tok != legacy:
		return fmt.Sprintf("admission %s differs from %s with no reason code", tok, legacy)
	case code == "":
		if want, reason := (ReferenceAdmitter{}).Admit(in, legacy); want != tok {
			return fmt.Sprintf("missing admission change to %s for %s", want, reason)
		}
		return ""
	case !fx.Deltas[code]:
		return fmt.Sprintf("admission difference %q is not an approved reason code", code)
	case tok == "" || deltaTokens[code][legacy] != tok || (code == "estimate" && !estimateExceedsCap(in)):
		return fmt.Sprintf("reason code %q does not allow admission %s for %s", code, tok, legacy)
	}
	return ""
}

func estimateExceedsCap(in Input) bool {
	return in.Lane == "native" && in.FiveHour.IsNum() && in.FiveHour.V+estimateSeedPts > maxPct
}

// Admit implements Admitter.
func (ReferenceAdmitter) Admit(in Input, legacy string) (string, string) {
	switch legacy {
	case BankStale, BankUnk:
		return "NO-LAUNCH", "token_map"
	case Proceed:
		if estimateExceedsCap(in) {
			return SkippedBnk, "estimate"
		}
	}
	return legacy, ""
}
