--------------------------- MODULE SuccessionTally ---------------------------
(***************************************************************************)
(* The successor chief's tally of its inherited workers' quote-backs: when *)
(* does it print COMPLETE. The tally is one read, so the model takes every *)
(* world of two workers, one of them with a relaunched second session, and *)
(* applies the rule to it.                                                 *)
(*                                                                         *)
(* Source mapping (scripts/handover/chief-kit/succession-tracker.sh):      *)
(*   Closed       doc_closed(): wrapped and its lock free. Only            *)
(*                worker_state() calls a missing doc closed, when its      *)
(*                token is not held. The model says so in every place, so  *)
(*                it prints COMPLETE in more cases than the code, never in *)
(*                fewer                                                    *)
(*   Replaced     worker_state(): a named successor and the lock free      *)
(*   LiveRows     resolve_live(): rows neither closed nor replaced         *)
(*   OneState     worker_state(): own, quoted-back, else closed or missing *)
(*   LabelState   the loop over labels: ambiguous, the live row, else the  *)
(*                first row, and closed only when every row is             *)
(*   Complete     the tally: all counted workers quoted back, or every     *)
(*                entry closed                                             *)
(*                                                                         *)
(* A session: quoted (its latest SUCCESSION bullet names this successor),  *)
(* wrapped, held (its queue lock or token is held: it is running), own     *)
(* (the successor dispatched it), named (it names a successor of its own), *)
(* gone (its doc cannot be read).                                          *)
(* Switches. As built: all FALSE. Each one is a wrong build.               *)
(* Left out: parsing of the Live state and the manifest (a malformed entry *)
(* is INCOMPLETE), RESUME chains, lockless rows, a missing token.          *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS
    RelayedCounts,       \* a relayed worker counts as quoted back
    ClosedIgnoresLock,   \* a wrapped doc is closed although its lock is held
    NewestRowOnly,       \* a label is judged on its newest row only
    EmptyIsComplete      \* nothing counted prints COMPLETE

Session == [quoted : BOOLEAN, wrapped : BOOLEAN, held : BOOLEAN,
            own : BOOLEAN, named : BOOLEAN, gone : BOOLEAN]

VARIABLES
    first,     \* first[l]: the first manifest row of label l
    two,       \* label "a" was relaunched: it has a second row
    second,    \* that row
    relayed,   \* labels the predecessor relayed to
    done       \* the tally ran

vars == <<first, two, second, relayed, done>>
Labels == {"a", "b"}
Blank == [quoted |-> FALSE, wrapped |-> FALSE, held |-> FALSE,
          own |-> FALSE, named |-> FALSE, gone |-> FALSE]

Rows(l) == IF l = "a" /\ two THEN <<first[l], second>> ELSE <<first[l]>>
RowSet(l) == {Rows(l)[i] : i \in 1..Len(Rows(l))}

Closed(s) == IF s.gone THEN ~s.held ELSE s.wrapped /\ (ClosedIgnoresLock \/ ~s.held)
Replaced(s) == ~s.gone /\ s.named /\ ~s.held

LiveRows(l) ==
    IF NewestRowOnly
    THEN LET s == Rows(l)[Len(Rows(l))] IN IF Closed(s) \/ Replaced(s) THEN {} ELSE {Len(Rows(l))}
    ELSE {i \in 1..Len(Rows(l)) : LET s == Rows(l)[i] IN
              IF s.gone THEN s.held ELSE ~Closed(s) /\ ~Replaced(s)}

OneState(s) ==
    IF s.gone THEN (IF s.held THEN "missing" ELSE "closed")
    ELSE IF Replaced(s) THEN "replaced"
    ELSE IF s.own THEN "own"
    ELSE IF s.quoted THEN "quoted"
    ELSE IF Closed(s) THEN "closed" ELSE "missing"

Judged(l) ==
    IF Cardinality(LiveRows(l)) > 1 THEN "ambiguous"
    ELSE IF LiveRows(l) # {} THEN OneState(Rows(l)[CHOOSE i \in LiveRows(l) : TRUE])
    ELSE OneState(IF NewestRowOnly THEN Rows(l)[Len(Rows(l))] ELSE Rows(l)[1])

LabelState(l) ==
    LET j == Judged(l) IN
    IF j = "closed" /\ ~NewestRowOnly /\ \E s \in RowSet(l) : ~Closed(s) THEN
        (IF l \in relayed /\ RelayedCounts THEN "quoted" ELSE "missing")
    ELSE IF j = "missing" /\ l \in relayed THEN (IF RelayedCounts THEN "quoted" ELSE "relayed")
    ELSE j

Counted == {l \in Labels : LabelState(l) \notin {"closed", "replaced", "own"}}
AllClosed == \A l \in Labels : LabelState(l) = "closed"
Complete ==
    IF Counted = {} THEN AllClosed \/ EmptyIsComplete
    ELSE \A l \in Counted : LabelState(l) = "quoted"

Init ==
    /\ first \in [Labels -> Session]
    /\ two \in BOOLEAN
    /\ second \in (IF two THEN Session ELSE {Blank})
    /\ relayed \in {{}, {"a"}}
    /\ done = FALSE

Next == ~done /\ done' = TRUE /\ UNCHANGED <<first, two, second, relayed>>
Spec == Init /\ [][Next]_vars

(* COMPLETE is never printed while a running session that the successor did *)
(* not dispatch has not quoted back to it.                                  *)
CompleteMeansEveryRunningSessionAnswered ==
    (done /\ Complete) =>
        \A l \in Labels : \A s \in RowSet(l) : (s.held /\ ~s.own) => s.quoted

(* With nothing counted, COMPLETE needs every entry closed.                 *)
\* Said from the rows, not through the label state the tally itself uses.
EmptyTallyNeedsEveryEntryClosed ==
    (done /\ Complete /\ Counted = {}) => \A l \in Labels : \A s \in RowSet(l) : Closed(s)
=============================================================================
