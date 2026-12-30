--------------------------- MODULE DbStateIngest ---------------------------
(***************************************************************************)
(* Two chiefs observe GitHub's open list while one hands over to the       *)
(* other; one ingester writes the observations into the state database.    *)
(*                                                                         *)
(* Source mapping:                                                         *)
(*   Start, Snap, End   scripts/state/observe.sh: the read is bounded by   *)
(*                      lo (end minus the measured duration and 1 s) and   *)
(*                      hi (wall clock after the read); it lands in spool/ *)
(*   Ingest             scripts/state/ingest.mjs processEntry(): one       *)
(*                      ingester (lockIngest), one transaction; an entry   *)
(*                      with lo <= the applied window's hi is discarded    *)
(*                      as stale, else prs and the window are replaced     *)
(*                                                                         *)
(* Red controls: Guard = "none" drops the refusal; Guard = "lo" compares   *)
(* with the applied window's start, so overlapping reads get through;      *)
(* Guard = "ge" also takes a read whose lo equals the applied hi.          *)
(*                                                                         *)
(* The wall clock (lo, hi) is coarser than the order of events, so it may  *)
(* show the same value once more; seq keeps the true order of the reads of *)
(* GitHub. Assumes one wall clock that is not stepped back.                *)
(* Left out: incomplete reads (they change no row), drafts, forks, the     *)
(* 200-row limit, and the choice of the newest entry per scope (here any   *)
(* entry may be ingested, which is more behaviour, not less).              *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS MaxReads, Guard

Chiefs == {"c1", "c2"}
WPRs   == {"p1", "p2"}
Empty  == [p \in WPRs |-> FALSE]
Idle   == [phase |-> "idle", lo |-> 0, at |-> 0, snap |-> Empty]

VARIABLES gh, chiefs, clock, reads, obs, spool, dbOpen, winLo, winHi, winAt, regress,
          seq,    \* the order of the reads of GitHub
          still   \* the wall clock has stood still once

vars == <<gh, chiefs, clock, reads, obs, spool, dbOpen, winLo, winHi, winAt, regress, seq, still>>

Active(c) == IF c = "c1" THEN chiefs \in {"c1", "both"} ELSE chiefs \in {"both", "c2"}

Init ==
  /\ gh = [p \in WPRs |-> "none"] /\ chiefs = "c1" /\ clock = 1 /\ reads = 0
  /\ obs = [c \in Chiefs |-> Idle] /\ spool = {} /\ dbOpen = Empty
  /\ winLo = 0 /\ winHi = 0 /\ winAt = 0 /\ regress = FALSE
  /\ seq = 0 /\ still = FALSE

(* The wall clock moves on, or once in a run shows the same value again.   *)
Tick ==
  \/ clock' = clock + 1 /\ still' = still
  \/ ~still /\ still' = TRUE /\ clock' = clock

GhMoves(p) ==
  /\ gh[p] # "merged"
  /\ gh' = [gh EXCEPT ![p] = IF @ = "none" THEN "open" ELSE "merged"]
  /\ UNCHANGED <<chiefs, clock, reads, obs, spool, dbOpen, winLo, winHi, winAt, regress, seq, still>>

Handover ==
  /\ chiefs # "c2"
  /\ chiefs' = IF chiefs = "c1" THEN "both" ELSE "c2"
  /\ obs' = IF chiefs = "both" THEN [obs EXCEPT !["c1"] = Idle] ELSE obs
  /\ UNCHANGED <<gh, clock, reads, spool, dbOpen, winLo, winHi, winAt, regress, seq, still>>

Start(c) ==
  /\ Active(c) /\ obs[c].phase = "idle" /\ reads < MaxReads
  /\ Tick /\ reads' = reads + 1
  /\ obs' = [obs EXCEPT ![c] = [Idle EXCEPT !.phase = "started", !.lo = clock']]
  /\ UNCHANGED <<gh, chiefs, spool, dbOpen, winLo, winHi, winAt, regress, seq>>

Snap(c) ==
  /\ obs[c].phase = "started"
  /\ seq' = seq + 1
  /\ obs' = [obs EXCEPT ![c].phase = "read", ![c].at = seq',
                        ![c].snap = [p \in WPRs |-> gh[p] = "open"]]
  /\ UNCHANGED <<gh, chiefs, clock, reads, spool, dbOpen, winLo, winHi, winAt, regress, still>>

End(c) ==
  /\ obs[c].phase = "read"
  /\ Tick
  /\ spool' = spool \cup {[lo |-> obs[c].lo, hi |-> clock', at |-> obs[c].at, snap |-> obs[c].snap]}
  /\ obs' = [obs EXCEPT ![c] = Idle]
  /\ UNCHANGED <<gh, chiefs, reads, dbOpen, winLo, winHi, winAt, regress, seq>>

Dies(c) ==
  /\ obs[c].phase # "idle"
  /\ obs' = [obs EXCEPT ![c] = Idle]
  /\ UNCHANGED <<gh, chiefs, clock, reads, spool, dbOpen, winLo, winHi, winAt, regress, seq, still>>

Newer(e) == CASE Guard = "window" -> e.lo > winHi
              [] Guard = "lo" -> e.lo > winLo
              [] Guard = "ge" -> e.lo >= winHi
              [] Guard = "none" -> TRUE

(* The choice of the entry stands here so that TLC names the step.         *)
Ingest == \E e \in spool :
  /\ spool' = spool \ {e}
  /\ IF Newer(e)
     THEN /\ dbOpen' = e.snap /\ winLo' = e.lo /\ winHi' = e.hi
          \* winAt is the newest read ever applied, so it never moves back
          /\ winAt' = IF e.at > winAt THEN e.at ELSE winAt
          /\ regress' = (regress \/ (e.at < winAt /\ e.snap # dbOpen))
     ELSE UNCHANGED <<dbOpen, winLo, winHi, winAt, regress>>
  /\ UNCHANGED <<gh, chiefs, clock, reads, obs, seq, still>>

Next ==
  \/ \E p \in WPRs : GhMoves(p)
  \/ Handover
  \/ \E c \in Chiefs : Start(c) \/ Snap(c) \/ End(c) \/ Dies(c)
  \/ Ingest

Spec == Init /\ [][Next]_vars

NoStaleIngest == ~regress
=============================================================================
