-------------------------- MODULE SpendLedger --------------------------
(***************************************************************************)
(* Concurrent reserve and settle on the one API credit ledger file.        *)
(*                                                                         *)
(* Source mapping, scripts/lib/api-credit-state.mjs creditState():         *)
(*   Lock    takeLock(lock, env)                                           *)
(*   Read    state = read(statePath)                                       *)
(*   Write   the headroom check, then save(statePath, state, ...): one     *)
(*           rename, so the write is atomic but the read before it is not. *)
(*           It saves the whole file as read: a change made since is lost. *)
(*           booked is the file; account and status are what each caller   *)
(*           was told, so a lost reservation still counts as money owed.   *)
(*   Unlock  releaseLock(lock)                                             *)
(*   Settle  settle: a.jobs[id].status = 'settled', the unused part of the *)
(*           reservation returns to the account that reserved it           *)
(* scripts/jira/src/release/allowance.ts anchorLedger() takes the same     *)
(* lock through the proof-anchor command, so it is one more writer here.   *)
(*                                                                         *)
(* Assumes enforce_budget = true, a fresh snapshot and equal caps.         *)
(* Left out: the sweep of timed-out reservations, rollover, a discrepancy, *)
(* over-estimates under HIMMEL_API_SNAPSHOT_OPTIONAL, and lock reclaim.    *)
(*                                                                         *)
(* Red controls: Locked = FALSE drops the lock; SettleOwn = FALSE lets a   *)
(* settle credit any account.                                              *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets

CONSTANTS Procs, Accounts, Cap, Cost, Actual, Locked, SettleOwn

None == 0

VARIABLES holder, pc, want, seen, booked, account, status

vars == <<holder, pc, want, seen, booked, account, status>>

Init ==
  /\ holder = None
  /\ pc = [p \in Procs |-> "start"]
  /\ want \in [Procs -> Accounts]
  /\ seen = [p \in Procs |-> [a \in Accounts |-> 0]]
  /\ booked = [a \in Accounts |-> 0]
  /\ account = [p \in Procs |-> None]
  /\ status = [p \in Procs |-> "none"]

Lock(p) ==
  /\ pc[p] = "start"
  /\ Locked => holder = None
  /\ holder' = IF Locked THEN p ELSE holder
  /\ pc' = [pc EXCEPT ![p] = "read"]
  /\ UNCHANGED <<want, seen, booked, account, status>>

Read(p) ==
  /\ pc[p] = "read"
  /\ seen' = [seen EXCEPT ![p] = booked]
  /\ pc' = [pc EXCEPT ![p] = "write"]
  /\ UNCHANGED <<holder, want, booked, account, status>>

Admit(p) ==
  /\ pc[p] = "write"
  /\ seen[p][want[p]] + Cost <= Cap
  /\ booked' = [seen[p] EXCEPT ![want[p]] = @ + Cost]
  /\ account' = [account EXCEPT ![p] = want[p]]
  /\ status' = [status EXCEPT ![p] = "reserved"]
  /\ pc' = [pc EXCEPT ![p] = "unlock"]
  /\ UNCHANGED <<holder, want, seen>>

Refuse(p) ==
  /\ pc[p] = "write"
  /\ seen[p][want[p]] + Cost > Cap
  /\ status' = [status EXCEPT ![p] = "refused"]
  /\ pc' = [pc EXCEPT ![p] = "unlock"]
  /\ UNCHANGED <<holder, want, seen, booked, account>>

Unlock(p) ==
  /\ pc[p] = "unlock"
  /\ holder' = IF Locked THEN None ELSE holder
  /\ pc' = [pc EXCEPT ![p] = "ran"]
  /\ UNCHANGED <<want, seen, booked, account, status>>

Settle(p, a) ==
  /\ pc[p] = "ran"
  /\ status[p] = "reserved"
  /\ holder = None
  /\ SettleOwn => a = account[p]
  /\ booked[a] >= Cost - Actual
  /\ booked' = [booked EXCEPT ![a] = @ - (Cost - Actual)]
  /\ status' = [status EXCEPT ![p] = "settled"]
  /\ UNCHANGED <<holder, pc, want, seen, account>>

Next == \E p \in Procs :
  \/ Lock(p) \/ Read(p) \/ Admit(p) \/ Refuse(p) \/ Unlock(p)
  \/ \E a \in Accounts : Settle(p, a)

Spec == Init /\ [][Next]_vars

OwedBy(p, a) ==
  IF account[p] # a THEN 0
  ELSE CASE status[p] = "reserved" -> Cost
         [] status[p] = "settled" -> Actual
         [] OTHER -> 0

RECURSIVE Sum(_, _)
Sum(S, a) == IF S = {} THEN 0
             ELSE LET p == CHOOSE x \in S : TRUE IN OwedBy(p, a) + Sum(S \ {p}, a)

NeverOverCap == \A a \in Accounts : Sum(Procs, a) <= Cap
BooksMatchJobs == \A a \in Accounts : booked[a] = Sum(Procs, a)
OneWriter == Locked =>
  Cardinality({p \in Procs : pc[p] \in {"read", "write", "unlock"}}) <= 1
=============================================================================
