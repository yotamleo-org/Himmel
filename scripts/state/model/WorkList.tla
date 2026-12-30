------------------------------ MODULE WorkList ------------------------------
(***************************************************************************)
(* One row of the list of work: two agents take it, give it back and       *)
(* answer it; the line pass delivers the answer.                           *)
(*                                                                         *)
(* Source mapping (scripts/state):                                         *)
(*   one action      db.mjs transact(): BEGIN IMMEDIATE to COMMIT          *)
(*   Open .. Miss    db.mjs writeRow(), one branch per op                  *)
(*   what it leaves  reducers.mjs row.open and changeRow()                 *)
(*   Holds           db.mjs writeRow(): held                               *)
(*   Fresh           db.mjs writeRow(): prev against the row's event_id    *)
(*   Read            db.mjs listRows(): the caller keeps the event_id      *)
(*   Lease           reducers.mjs CLAIM_MS; one tick of the clock          *)
(*                                                                         *)
(* Fault names one refusal of writeRow() that is taken out; "none" is the  *)
(* code as it is. check.mjs takes the same refusal out of the real code.   *)
(*                                                                         *)
(* Left out: refused calls and calls that write nothing (they change no    *)
(* row), a second row with the same text, the order of work (type line),   *)
(* rows that only an importer writes, and a wall clock that is set back.   *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Agents, MaxWrites, MaxClock, Fault

VARIABLES row, clock,
          seen,   \* the version each reader saw last, 0 = none
          last    \* the last write: who, what it named, and the row before it

vars == <<row, clock, seen, last>>

Lease   == 1
Readers == Agents \cup {"line"}
NoRow   == [state |-> "none", owner |-> "none", until |-> 0, version |-> 0, answer |-> "none"]

Init ==
  /\ row = NoRow /\ clock = 0
  /\ seen = [r \in Readers |-> 0]
  /\ last = [by |-> "none", named |-> 0, at |-> 0, was |-> NoRow]

Waiting == row.state \in {"open", "claimed"}
Running == row.state = "claimed" /\ (Fault = "forever" \/ row.until > clock)
Holds(a, fault) == Fault # fault /\ Running /\ row.owner # a

(* A write may name the version its reader saw last.                       *)
Fresh(r, named) == named => (seen[r] # 0 /\ (Fault = "version" \/ seen[r] = row.version))

Write(by, named, new) ==
  /\ row' = [new EXCEPT !.version = row.version + 1]
  /\ last' = [by |-> by, named |-> IF named THEN seen[by] ELSE 0, at |-> clock, was |-> row]
  /\ UNCHANGED <<clock, seen>>

Open == row.state = "none" /\ Write("asker", FALSE, [row EXCEPT !.state = "open"])

Claim(a, named) ==
  /\ Waiting /\ ~Holds(a, "claim") /\ Fresh(a, named)
  /\ Write(a, named, [row EXCEPT !.state = "claimed", !.owner = a, !.until = clock + Lease])

Release(a, named) ==
  /\ row.state = "claimed" /\ ~Holds(a, "release") /\ Fresh(a, named)
  /\ Write(a, named, [row EXCEPT !.state = "open", !.owner = "none", !.until = 0])

Answer(a, named) ==
  /\ row.state # "none" /\ Fresh(a, named) /\ ~Holds(a, "answer")
  /\ Waiting \/ (Fault = "again" /\ row.answer # a)
  /\ Write(a, named, [row EXCEPT !.state = "answered", !.answer = a,
       !.until = IF row.owner = a /\ row.until # 0 THEN clock + Lease ELSE row.until])

(* Only a miss must name the version. *)
Miss ==
  /\ row.state = "answered" /\ Fresh("line", TRUE)
  /\ Write("line", TRUE, row)

Deliver(named) ==
  /\ row.state = "answered" /\ Fresh("line", named)
  /\ Write("line", named, [row EXCEPT !.state = "delivered", !.until = 0])

Read(r) ==
  /\ seen[r] # row.version
  /\ seen' = [seen EXCEPT ![r] = row.version]
  /\ UNCHANGED <<row, clock, last>>

Tick == clock' = clock + 1 /\ UNCHANGED <<row, seen, last>>

Next ==
  \/ Open
  \/ \E a \in Agents, named \in BOOLEAN : Claim(a, named) \/ Release(a, named) \/ Answer(a, named)
  \/ Miss
  \/ \E named \in BOOLEAN : Deliver(named)
  \/ \E r \in Readers : Read(r)
  \/ Tick

Spec == Init /\ [][Next]_vars

Bound == row.version <= MaxWrites /\ clock <= MaxClock

(* While a claim runs, only its holder writes the row.                     *)
HolderKeeps ==
  (last.was.state = "claimed" /\ last.was.until > last.at) => last.by = last.was.owner

(* The first answer stays, and a delivered row is closed.                  *)
FirstAnswerStays ==
  /\ last.was.state = "answered" => (row.state \in {"answered", "delivered"} /\ row.answer = last.was.answer)
  /\ last.was.state # "delivered"

(* A write that names the version it read lands on that version only.      *)
NamedVersion == last.named # 0 => last.named = last.was.version

(* A claim whose time has run out can be taken by anybody.                 *)
ComesFree ==
  (row.state = "claimed" /\ row.until <= clock) => \A a \in Agents : ENABLED Claim(a, FALSE)

(* For the drawing: two rows that allow the same steps are one state.      *)
ChartView == <<row.state, row.owner, row.until > clock>>
=============================================================================
