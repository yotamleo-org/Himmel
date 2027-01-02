----------------------------- MODULE MergeGreen -----------------------------
(***************************************************************************)
(* One change in the merge service: the chief hands a version in and may   *)
(* put a hold on it, a builder pushes a new version, and one round of the  *)
(* service decides about the version it has read.                          *)
(*                                                                         *)
(* Source mapping (scripts/station-ops/merge-green.sh):                    *)
(*   Add       add(): the note is replaced in one rename                   *)
(*   Hold      a line in holds, or the file off.pr-N                       *)
(*   Push      the builder; GitHub names the new version from then on      *)
(*   Start     one(): reads the version from the note, then the holds      *)
(*   Ask       one(): gh pr view, the version GitHub has now               *)
(*   GiveBack  away(), for back(): moves the note it has read              *)
(*   Merge     one(): gh pr merge --match-head-commit                      *)
(*                                                                         *)
(* Fault names one rule that is taken out; "none" is the plan:             *)
(*   anynote   away() moves the note that lies there now, not only the one *)
(*             the round has read                                          *)
(*   onelook   the holds are read at the start only                        *)
(*                                                                         *)
(* Assumes that steps with no question to GitHub between them are one: the *)
(* start with a hold. The second look at the holds and the merge are one   *)
(* too, although one question lies between: a hold set in that moment is   *)
(* too late, as one set after the merge is.                                *)
(* Left out: checks, trust paths and lines (they read one version and      *)
(* change nothing), two rounds at once (the timer allows one), a stack,    *)
(* GitHub's own merge queue.                                               *)
(***************************************************************************)
EXTENDS Naturals

CONSTANT Fault

VARIABLES note,    \* the version handed in, 0 = none
          github,  \* the version GitHub has
          hold, pc,
          seen,    \* the version this round has read
          moved,   \* the last note given back: what it held, what was judged
          merged,  \* the version on main, 0 = none
          late     \* merged although a hold stood

vars == <<note, github, hold, pc, seen, moved, merged, late>>

Init ==
  /\ note = 1 /\ github = 1 /\ hold = FALSE /\ pc = "idle" /\ seen = 0
  /\ moved = [held |-> 0, judged |-> 0] /\ merged = 0 /\ late = FALSE

Push ==
  /\ github = 1 /\ merged = 0
  /\ github' = 2
  /\ UNCHANGED <<note, hold, pc, seen, moved, merged, late>>

Add ==
  /\ note # github /\ merged = 0
  /\ note' = github
  /\ UNCHANGED <<github, hold, pc, seen, moved, merged, late>>

Hold ==
  /\ ~hold /\ merged = 0
  /\ hold' = TRUE
  /\ UNCHANGED <<note, github, pc, seen, moved, merged, late>>

Start ==
  /\ pc = "idle" /\ note # 0
  /\ seen' = note
  /\ IF hold
     THEN note' = 0 /\ moved' = [held |-> note, judged |-> note] /\ pc' = "idle"
     ELSE pc' = "ask" /\ UNCHANGED <<note, moved>>
  /\ UNCHANGED <<github, hold, merged, late>>

Ask ==
  /\ pc = "ask"
  /\ pc' = IF github = seen THEN "merge" ELSE "back"
  /\ UNCHANGED <<note, github, hold, seen, moved, merged, late>>

GiveBack ==
  /\ pc = "back"
  /\ pc' = "idle"
  /\ IF note # 0 /\ (note = seen \/ Fault = "anynote")
     THEN note' = 0 /\ moved' = [held |-> note, judged |-> seen]
     ELSE UNCHANGED <<note, moved>>
  /\ UNCHANGED <<github, hold, seen, merged, late>>

Merge ==
  /\ pc = "merge"
  /\ IF hold /\ Fault # "onelook"
     THEN pc' = "back" /\ UNCHANGED <<merged, late>>
     ELSE /\ pc' = "idle"
          /\ merged' = IF github = seen THEN seen ELSE merged
          /\ late' = (hold /\ github = seen)
  /\ UNCHANGED <<note, github, hold, seen, moved>>

Next == Push \/ Add \/ Hold \/ Start \/ Ask \/ GiveBack \/ Merge
Spec == Init /\ [][Next]_vars

(* Only a version that the round has judged is given back.                 *)
NewHandInStays == moved.held = moved.judged
(* A change on hold does not reach main.                                   *)
HoldStops == ~late
=============================================================================
