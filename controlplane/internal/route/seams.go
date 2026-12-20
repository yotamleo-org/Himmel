package route

import "errors"

// The engine reaches every outside fact through the interfaces in this file.
// Nothing here is implemented yet and nothing calls the engine.

var (
	// ErrBusy is a store that could not take its write lock in time.
	ErrBusy = errors.New("route: store busy")
	// ErrLocked is control state that does not verify.
	ErrLocked = errors.New("route: control state locked")
)

// Proc is an OS process identity: a pid alone can be reused.
type Proc struct {
	PID   int
	Start int64
}

// Step is one chain entry. Kind is "model" or "claude_floor".
type Step struct {
	Position                     int
	Kind, Provider, Access       string
	Model, Depth, OnUnknown      string
	APIAccount                   string
	Below                        int
	RequireNoCooldown, NamedOnly bool
	Enabled                      bool
}

// Chain is a signed or derived policy. Ref names that exact policy.
type Chain struct {
	Ref                        string
	Steps                      []Step
	WhenExhausted, CrossFamily string
}

// Hold is one window reservation in centi-points.
type Hold struct {
	Bank, Window string
	Cp           int
}

// Row is one admission. OpenHolds is filled by the store on every read.
type Row struct {
	ID, Fingerprint, Group      string
	Ordinal                     int
	State, Verdict, Reason      string
	PolicyRef                   string
	Position                    int
	Account, BindingSHA         string
	Reported                    bool
	Owner, Session, Claimant    Proc
	Created, Expires            int64
	HandedOff, Ended, ClaimedAt int64
	Delegate, Nonce, Outcome    string
	OpenHolds                   int
}

// Tx is one serialised store transaction. Open lists every row that can still
// move: admitted, handed_off, running, overlong, delegated with no Outcome,
// and ended while it has open holds. Listing more is harmless.
type Tx interface {
	Head() (int64, error)
	Get(id string) (Row, bool, error)
	Group(group string) ([]Row, error)
	Open() ([]Row, error)
	Put(Row) error
	Reserve(id string, holds []Hold, expires int64) error
	Release(id, reason string) error
}

// Store serialises Write and discards it whole when fn returns an error.
type Store interface {
	Write(fn func(Tx) error) error
	Read(fn func(Tx) error) error
}

type Policies interface {
	// Lookup returns the signed chain of exactly (repo, role); repo may be "*".
	Lookup(tx Tx, repo, role string) (Chain, bool, error)
	Default(tx Tx, role string) (Chain, error)
	// Floor is the lowest model class that may take kind, or "".
	Floor(kind string) string
}

type Model struct{ Family, Class string }

type Providers interface {
	Enabled(provider string) bool
	Model(provider, model string) (Model, bool)
	// Allows is the egress verdict for one corpus class.
	Allows(provider, corpus string) bool
	// Corpora is every corpus class, used when a request names none.
	Corpora() []string
}

type Account struct {
	ID, Key, Observed, Health string
	Active                    bool
	CheckedAt                 int64
}

type Auth interface {
	Account(tx Tx, provider, access, apiAccount string) (Account, bool, error)
	// Identity is what the provider's CLI reports in home right now.
	Identity(a Account, home string) (string, error)
	// Proof is the credential proof of an API-key account.
	Proof(a Account) error
}

type Ask struct {
	Step       Step
	Account    Account
	Rail, Role string
	Now        int64
}

// Reading is the quota verdict: ADMIT, ADMIT-WARN, SKIPPED-BANK or
// SKIPPED-FLEET. TTL is the job lifetime in seconds.
type Reading struct {
	Verdict, Reason string
	Holds           []Hold
	Warnings        []string
	TTL             int64
}

type Quota interface {
	Evaluate(tx Tx, ask Ask) (Reading, error)
	// Settle releases or carries holds that a fresh reading settles or resets.
	Settle(tx Tx, now int64) error
	// Condition probes an ended job's account, outside any transaction:
	// "rate_limited", "credential_rejected", "credit_below_floor" or "".
	Condition(row Row) (string, error)
}

type Procs interface{ Alive(Proc) bool }

// Receipt is one delegation file: kind "json" is the launcher's receipt and
// "auth" the runner's authorization.
type Receipt struct {
	Correlation, Nonce, Phase string
	Exit                      *int
	LauncherPID               int
	LauncherStart             int64
}

type Receipts interface {
	Receipt(id, kind string) (Receipt, bool, error)
	// Create is an exclusive create: false means the file already exists.
	Create(id, kind string, r Receipt) (bool, error)
}

type Event struct{ DispatchID, Op, Verdict, Reason string }

type Ledger interface{ Append(Event) }
