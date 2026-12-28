------------------------------ MODULE CiLease ------------------------------
(***************************************************************************)
(* The CI queue's claim and lease protocol: local clients claim over HTTP, *)
(* the queue machine's scheduler claims for the lanes it starts, and one   *)
(* append-only ledger holds the state.                                     *)
(*                                                                         *)
(* Source mapping (scripts/ci-orchestrator/src/):                          *)
(*   ClientClaim     server.ts /claim: nextClaimable + grantClaim, one     *)
(*                   synchronous turn                                      *)
(*   Renew           server.ts /renew and the scheduler's keepalive        *)
(*                   (lease.ts renewLease)                                 *)
(*   ClientComplete  server.ts /complete: refused without a live claim     *)
(*   Sched...        scheduler.ts tick(): queued snapshot, grantClaim      *)
(*                   (native lanes too), await dispatch, append dispatch   *)
(*                   only while the claim is live, poll, verdict, complete *)
(*   status          ledger.ts reduce()                                    *)
(*                                                                         *)
(* Switches. As built: NativeClaims, FenceComplete, FenceDispatch = TRUE.  *)
(* A client's report or a dispatch record is stale unless its claim is     *)
(* live: an ended lease is not live, also before anybody else takes the    *)
(* job. The scheduler's verdict and complete for a running job check no    *)
(* claim. Renews is not a switch of the code but what a run assumes of     *)
(* holders: with renews = TRUE a live holder renews in time, so its lease  *)
(* does not lapse under                                                    *)
(* it. With FALSE a holder that is still running can lose its lease; the   *)
(* claim checks must still keep its appends out, but the job then has two  *)
(* runners, which a lease alone cannot stop. The design run takes both.    *)
(*                                                                         *)
(* Left out: two clients under one claimant id (the client's default is    *)
(* "local"), a second writer of the ledger, a tick that dies or whose      *)
(* dispatch throws, routing and dedup, status posting and its retries.     *)
(* Also left out, with no sender in production code today: a second        *)
(* /submit of a known job, which puts it back to queued unchecked, and the *)
(* lease-expire event. "No job moves backwards" holds only without them.   *)
(* The client that runs a claimed job is not wired in the code yet.        *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets

CONSTANTS Clients, TTL, MaxTime, MaxPasses, Renews, FenceComplete, FenceDispatch, NativeClaims

None == 0
VM == 3
Jobs == {1, 2}            \* 1: a dispatched lane, 2: a native lane
Native(j) == j = 2
Rank == [s \in {"queued", "claimed", "running", "verdict", "done"} |->
           CASE s = "queued" -> 0 [] s = "claimed" -> 1 [] s = "running" -> 2
             [] s = "verdict" -> 3 [] s = "done" -> 4]
First(S) == IF 1 \in S THEN 1 ELSE 2

VARIABLES
  now, status, lease, claimant,
  runners,      \* ghost: actors whose run of the job is in flight
  holds,        \* the job a client is running, 0 = none
  spc,          \* scheduler phase: idle | route | await | poll | report
  todo,         \* the scheduler's snapshot for the current phase
  cur,          \* the job whose dispatch is awaited
  passes,
  staleWrite,   \* ghost: an append by an actor without the right to it
  resurrected,  \* ghost: an append moved a job backwards
  renews        \* chosen once: live holders renew in time

vars == <<now, status, lease, claimant, runners, holds, spc, todo, cur, passes, staleWrite, resurrected, renews>>
sched == <<spc, todo, cur, passes>>

Claimable(j) == status[j] = "queued" \/ (status[j] = "claimed" /\ lease[j] <= now)
Live(j, a) == status[j] = "claimed" /\ claimant[j] = a /\ lease[j] > now
StaleW(w, j) == claimant[j] \notin {None, w}
Back(j, new) == Rank[new] < Rank[status[j]]

Init ==
  /\ now = 0
  /\ status = [j \in Jobs |-> "queued"]
  /\ lease = [j \in Jobs |-> 0]
  /\ claimant = [j \in Jobs |-> None]
  /\ runners = [j \in Jobs |-> {}]
  /\ holds = [c \in Clients |-> 0]
  /\ spc = "idle" /\ todo = {} /\ cur = 0 /\ passes = 0
  /\ staleWrite = FALSE /\ resurrected = FALSE
  /\ renews \in Renews

Advance ==
  /\ now < MaxTime
  /\ renews => \A j \in Jobs : (status[j] = "claimed" /\ claimant[j] \in runners[j]) => now + 1 < lease[j]
  /\ now' = now + 1
  /\ UNCHANGED <<status, lease, claimant, runners, holds, sched, staleWrite, resurrected>>

Renew(a, j) ==
  /\ Live(j, a) /\ a \in runners[j]
  /\ lease' = [lease EXCEPT ![j] = now + TTL]
  /\ UNCHANGED <<now, status, claimant, runners, holds, sched, staleWrite, resurrected>>

ClientClaim(c) ==
  /\ holds[c] = 0
  /\ \E j \in Jobs : Claimable(j)
  /\ LET j == IF Claimable(1) THEN 1 ELSE 2 IN
       /\ resurrected' = (resurrected \/ Back(j, "claimed"))
       /\ status' = [status EXCEPT ![j] = "claimed"]
       /\ lease' = [lease EXCEPT ![j] = now + TTL]
       /\ claimant' = [claimant EXCEPT ![j] = c]
       /\ runners' = [runners EXCEPT ![j] = @ \cup {c}]
       /\ holds' = [holds EXCEPT ![c] = j]
  /\ UNCHANGED <<now, sched, staleWrite>>

(* The client's run ends and it reports. A refused report changes nothing.  *)
ClientComplete(c) ==
  /\ holds[c] # 0
  /\ LET j == holds[c] IN
       /\ runners' = [runners EXCEPT ![j] = @ \ {c}]
       /\ holds' = [holds EXCEPT ![c] = 0]
       /\ IF FenceComplete => Live(j, c)
          THEN /\ staleWrite' = (staleWrite \/ ~Live(j, c))
               /\ status' = [status EXCEPT ![j] = "done"]
          ELSE UNCHANGED <<status, staleWrite>>
  /\ UNCHANGED <<now, lease, claimant, sched, resurrected>>

ClientDies(c) ==
  /\ holds[c] # 0
  /\ runners' = [runners EXCEPT ![holds[c]] = @ \ {c}]
  /\ holds' = [holds EXCEPT ![c] = 0]
  /\ UNCHANGED <<now, status, lease, claimant, sched, staleWrite, resurrected>>

SchedSnapshot ==
  /\ spc = "idle" /\ passes < MaxPasses
  /\ todo' = {j \in Jobs : status[j] = "queued"}
  /\ spc' = "route" /\ passes' = passes + 1
  /\ UNCHANGED <<now, status, lease, claimant, runners, holds, cur, staleWrite, resurrected>>

(* Native lane: claim, then `dispatch`, in one synchronous turn.            *)
SchedNative ==
  /\ spc = "route" /\ todo # {} /\ Native(First(todo))
  /\ LET j == First(todo) IN
       /\ todo' = todo \ {j}
       /\ IF NativeClaims => Claimable(j)
          THEN /\ claimant' = IF NativeClaims THEN [claimant EXCEPT ![j] = VM] ELSE claimant
               /\ lease' = IF NativeClaims THEN [lease EXCEPT ![j] = now + TTL] ELSE lease
               /\ staleWrite' = (staleWrite \/ (~NativeClaims /\ StaleW(VM, j)))
               /\ resurrected' = (resurrected \/ Back(j, "running"))
               /\ status' = [status EXCEPT ![j] = "running"]
               /\ runners' = [runners EXCEPT ![j] = @ \cup {VM}]
          ELSE UNCHANGED <<status, lease, claimant, runners, staleWrite, resurrected>>
  /\ UNCHANGED <<now, holds, spc, cur, passes>>

(* Dispatched lane: claim, start the run, wait for the adapter.             *)
SchedClaim ==
  /\ spc = "route" /\ todo # {} /\ ~Native(First(todo))
  /\ LET j == First(todo) IN
       IF Claimable(j)
       THEN /\ resurrected' = (resurrected \/ Back(j, "claimed"))
            /\ status' = [status EXCEPT ![j] = "claimed"]
            /\ lease' = [lease EXCEPT ![j] = now + TTL]
            /\ claimant' = [claimant EXCEPT ![j] = VM]
            /\ runners' = [runners EXCEPT ![j] = @ \cup {VM}]
            /\ cur' = j /\ spc' = "await"
            /\ UNCHANGED <<todo, staleWrite>>
       ELSE /\ todo' = todo \ {j}
            /\ UNCHANGED <<status, lease, claimant, runners, cur, spc, staleWrite, resurrected>>
  /\ UNCHANGED <<now, holds, passes>>

SchedDispatchAppend ==
  /\ spc = "await"
  /\ IF FenceDispatch => Live(cur, VM)
     THEN /\ staleWrite' = (staleWrite \/ ~Live(cur, VM))
          /\ resurrected' = (resurrected \/ (status[cur] \in {"queued", "claimed"} /\ Back(cur, "running")))
          /\ status' = IF status[cur] \in {"queued", "claimed"} THEN [status EXCEPT ![cur] = "running"] ELSE status
     ELSE UNCHANGED <<status, staleWrite, resurrected>>
  /\ todo' = todo \ {cur} /\ cur' = 0 /\ spc' = "route"
  /\ UNCHANGED <<now, lease, claimant, runners, holds, passes>>

(* A run whose dispatch record was refused still ends on its own.          *)
OrphanEnds(j) ==
  /\ VM \in runners[j] /\ status[j] # "running" /\ cur # j
  /\ runners' = [runners EXCEPT ![j] = @ \ {VM}]
  /\ UNCHANGED <<now, status, lease, claimant, holds, sched, staleWrite, resurrected>>

SchedPollSnap ==
  /\ spc = "route" /\ todo = {}
  /\ todo' = {j \in Jobs : status[j] = "running"}
  /\ spc' = "poll"
  /\ UNCHANGED <<now, status, lease, claimant, runners, holds, cur, passes, staleWrite, resurrected>>

SchedPoll ==
  /\ spc = "poll" /\ todo # {}
  /\ LET j == First(todo) IN
       /\ todo' = todo \ {j}
       /\ \/ /\ VM \in runners[j]
             /\ staleWrite' = (staleWrite \/ StaleW(VM, j))
             /\ resurrected' = (resurrected \/ Back(j, "verdict"))
             /\ status' = [status EXCEPT ![j] = "verdict"]
             /\ runners' = [runners EXCEPT ![j] = @ \ {VM}]
          \/ UNCHANGED <<status, runners, staleWrite, resurrected>>
  /\ UNCHANGED <<now, lease, claimant, holds, spc, cur, passes>>

SchedReportSnap ==
  /\ spc = "poll" /\ todo = {}
  /\ todo' = {j \in Jobs : status[j] = "verdict"}
  /\ spc' = "report"
  /\ UNCHANGED <<now, status, lease, claimant, runners, holds, cur, passes, staleWrite, resurrected>>

SchedComplete ==
  /\ spc = "report" /\ todo # {}
  /\ LET j == First(todo) IN
       /\ staleWrite' = (staleWrite \/ StaleW(VM, j))
       /\ status' = [status EXCEPT ![j] = "done"]
       /\ todo' = todo \ {j}
  /\ UNCHANGED <<now, lease, claimant, runners, holds, spc, cur, passes, resurrected>>

SchedEnd ==
  /\ spc = "report" /\ todo = {}
  /\ spc' = "idle"
  /\ UNCHANGED <<now, status, lease, claimant, runners, holds, todo, cur, passes, staleWrite, resurrected>>

Step ==
  \/ Advance
  \/ \E a \in Clients \cup {VM}, j \in Jobs : Renew(a, j)
  \/ \E c \in Clients : ClientClaim(c) \/ ClientComplete(c) \/ ClientDies(c)
  \/ \E j \in Jobs : OrphanEnds(j)
  \/ SchedSnapshot \/ SchedNative \/ SchedClaim \/ SchedDispatchAppend
  \/ SchedPollSnap \/ SchedPoll \/ SchedReportSnap \/ SchedComplete \/ SchedEnd

Next == Step /\ UNCHANGED renews

Spec == Init /\ [][Next]_vars

AtMostOneRunner == \A j \in Jobs : Cardinality(runners[j]) <= 1
DoneMeansNoRunner == \A j \in Jobs : status[j] = "done" => runners[j] = {}
OneRunnerWhileRenewed == renews => AtMostOneRunner
DoneMeansNoRunnerWhileRenewed == renews => DoneMeansNoRunner
NoStaleHolderWrite == ~staleWrite
NoResurrection == ~resurrected
=============================================================================
