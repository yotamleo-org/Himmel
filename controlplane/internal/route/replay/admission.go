package replay

// Admitter is the decision engine seam. The S3 engine is linked behind it
// when it lands; until then ReferenceAdmitter is the offline reference.
type Admitter interface {
	// Admit returns the full admission token for an input whose legacy
	// projection is legacy, and a reason code when it differs.
	Admit(in Input, legacy string) (token, reason string)
}

// ReferenceAdmitter is the offline reference: no store, no clock, no holds.
type ReferenceAdmitter struct{}

// estimateSeedPts is the 200 cp five-hour seed estimate, in points.
const estimateSeedPts = 2.0

// Admit implements Admitter.
func (ReferenceAdmitter) Admit(in Input, legacy string) (string, string) {
	switch legacy {
	case BankStale, BankUnk:
		return "NO-LAUNCH", "token_map"
	case Proceed:
		if in.Lane != "openrouter" && in.FiveHour.IsNum() && in.FiveHour.V+estimateSeedPts > 100 {
			return SkippedBnk, "estimate"
		}
	}
	return legacy, ""
}
