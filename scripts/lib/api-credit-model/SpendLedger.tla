-------------------------- MODULE SpendLedger --------------------------
(***************************************************************************)
(* Three programs book money on the one API credit ledger file.            *)
(*                                                                         *)
(* The rules in plain words:                                               *)
(*   BooksMatchJobs  the file holds what every caller was told             *)
(*   NeverOverCap    no account owes more than its cap                     *)
(*                                                                         *)
(* Source mapping, scripts/lib/api-credit-state.mjs creditState():         *)
(*   Lock    takeLock(lock, env)                                           *)
(*   Read    openLedger(...): the whole file                               *)
(*   Admit   the headroom check, then save(statePath, state, ...): one     *)
(*           rename. It saves the whole file as read, so a change made     *)
(*           since is lost, also one on another account.                   *)
(*   Refuse  the headroom check says insufficient-headroom                 *)
(*   Unlock  releaseLock(lock)                                             *)
(*   Settle  settle, under the same lock: the unused part returns          *)
(* booked is the file. account and status are what each caller was told,   *)
(* so a lost reservation still counts as money owed.                       *)
(*                                                                         *)
(* Fault names one rule of the code that is taken out; "none" is the code  *)
(* as it is. check.mjs takes the same rule out of a copy of the real code: *)
(*   nolock  nobody waits for the lock                                     *)
(*   cap     a reservation is not held against the headroom                *)
(*   twice   a job that is settled can be settled again, for less          *)
(*                                                                         *)
(* Assumes enforce_budget = true and equal caps.                           *)
(* Left out: the snapshot of the provider, the sweep of reservations that  *)
(* timed out, rollover, a discrepancy, a lock whose holder died, and       *)
(* proof-anchor (it sets the row count a proof starts from).               *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Procs, Accounts, Cap, Cost, Actual, Fault

VARIABLES holder, pc, want, seen, booked, account, status

vars == <<holder, pc, want, seen, booked, account, status>>

Init ==
  /\ holder = "nobody"
  /\ pc = [p \in Procs |-> "start"]
  /\ want \in [Procs -> Accounts]
  /\ seen = [p \in Procs |-> [a \in Accounts |-> 0]]
  /\ booked = [a \in Accounts |-> 0]
  /\ account = [p \in Procs |-> "none"]
  /\ status = [p \in Procs |-> "none"]

Lock(p) ==
  /\ pc[p] = "start"
  /\ holder = "nobody" \/ Fault = "nolock"
  /\ holder' = p
  /\ pc' = [pc EXCEPT ![p] = "read"]
  /\ UNCHANGED <<want, seen, booked, account, status>>

Read(p) ==
  /\ pc[p] = "read"
  /\ seen' = [seen EXCEPT ![p] = booked]
  /\ pc' = [pc EXCEPT ![p] = "write"]
  /\ UNCHANGED <<holder, want, booked, account, status>>

Fits(p) == seen[p][want[p]] + Cost <= Cap \/ Fault = "cap"

Admit(p) ==
  /\ pc[p] = "write" /\ Fits(p)
  /\ booked' = [seen[p] EXCEPT ![want[p]] = @ + Cost]
  /\ account' = [account EXCEPT ![p] = want[p]]
  /\ status' = [status EXCEPT ![p] = "reserved"]
  /\ pc' = [pc EXCEPT ![p] = "unlock"]
  /\ UNCHANGED <<holder, want, seen>>

Refuse(p) ==
  /\ pc[p] = "write" /\ ~Fits(p)
  /\ status' = [status EXCEPT ![p] = "refused"]
  /\ pc' = [pc EXCEPT ![p] = "unlock"]
  /\ UNCHANGED <<holder, want, seen, booked, account>>

Unlock(p) ==
  /\ pc[p] = "unlock"
  /\ holder' = "nobody"
  /\ pc' = [pc EXCEPT ![p] = "ran"]
  /\ UNCHANGED <<want, seen, booked, account, status>>

Settle(p) ==
  /\ pc[p] = "ran"
  /\ holder = "nobody" \/ Fault = "nolock"
  /\ status[p] = "reserved" \/ (status[p] = "settled" /\ Fault = "twice")
  /\ booked' = [booked EXCEPT ![account[p]] = @ - (IF status[p] = "reserved" THEN Cost - Actual ELSE Actual)]
  /\ status' = [status EXCEPT ![p] = IF @ = "reserved" THEN "settled" ELSE "again"]
  /\ UNCHANGED <<holder, pc, want, seen, account>>

Next == \E p \in Procs :
  Lock(p) \/ Read(p) \/ Admit(p) \/ Refuse(p) \/ Unlock(p) \/ Settle(p)

Spec == Init /\ [][Next]_vars

OwedBy(p, a) ==
  IF account[p] # a THEN 0
  ELSE CASE status[p] = "reserved" -> Cost
         [] status[p] \in {"settled", "again"} -> Actual
         [] OTHER -> 0

RECURSIVE Sum(_, _)
Sum(S, a) == IF S = {} THEN 0
             ELSE LET p == CHOOSE x \in S : TRUE IN OwedBy(p, a) + Sum(S \ {p}, a)

BooksMatchJobs == \A a \in Accounts : booked[a] = Sum(Procs, a)
NeverOverCap == \A a \in Accounts : Sum(Procs, a) <= Cap
=============================================================================
