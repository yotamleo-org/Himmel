----------------------------- MODULE QueueLock -----------------------------
(***************************************************************************)
(* One queue lock whose holder looks dead. Five programs reach for it at   *)
(* the same time, each once:                                               *)
(*   Beat..   the holder, not dead after all, refreshes the lock           *)
(*   Give..   the holder gives it back                                     *)
(*   Take..   somebody takes it over from the dead holder                  *)
(*   Plain    somebody takes it when it is free                            *)
(*   Reap..   the clean-up of dead locks (status --sweep --reap-dead)      *)
(*                                                                         *)
(* The rules in plain words:                                               *)
(*   OnlyWhatWasRead  nobody deletes another lock than the one they read   *)
(*   SignOfLife       a lock refreshed since it was read is not taken      *)
(*   RecordFits       the record in a lock names the holder of that lock   *)
(*                                                                         *)
(* Source mapping (scripts/handover/queue-lock.sh); one action is what     *)
(* happens between two stops of check.mjs:                                 *)
(*   Beat*   queue_lock_heartbeat, _ql_write_owner                         *)
(*   Give*   queue_lock_release, _ql_release_remove                        *)
(*   Take*   queue_lock_acquire, the takeover                              *)
(*   Plain   queue_lock_acquire, _ql_publish: one mv                       *)
(*   Reap*   _ql_sweep_one_root                                            *)
(*   Age     a claim gets 120 seconds old: its program hangs, or the       *)
(*           computer slept                                                *)
(* Steps under the lock of the queue folder (_ql_with_queue_mutation) are  *)
(* one action: taking and dropping a claim, the heartbeat's write, the     *)
(* takeover's removal.                                                     *)
(*                                                                         *)
(* Fault names one rule of the code that is taken out; "none" is the code  *)
(* as it is. check.mjs takes the same rule out of a copy of the real code. *)
(* "reap" and "reaplate" are one fault. Without the heartbeats the second  *)
(* shows the longer path, on which somebody else owns the lock by then.    *)
(*                                                                         *)
(* Left out: the forced release, adopt, locks under an old key, the        *)
(* liveness file, a removal or a write that fails halfway, and two         *)
(* heartbeats within one second.                                           *)
(***************************************************************************)
EXTENDS Naturals

CONSTANT Fault

VARIABLES lock,    \* gen: whose lock lies there, 0 = none; rec: whom its record names; beat: heartbeats so far
          claim,   \* by: who may replace the lock now; old: past 120 seconds
          beater, giver, taker, plain, reaper,
          cut      \* the last deletion: the lock it hit, and what its program had read

vars == <<lock, claim, beater, giver, taker, plain, reaper, cut>>

Free == [gen |-> 0, rec |-> 0, beat |-> 0]
Idle == [pc |-> "idle", gen |-> 0, beat |-> 0]
None == [by |-> "none", old |-> FALSE]

Init ==
  /\ lock = [gen |-> 1, rec |-> 1, beat |-> 0]
  /\ claim = None
  /\ beater = Idle /\ giver = Idle /\ taker = Idle /\ plain = Idle /\ reaper = Idle
  /\ cut = [gen |-> 0, read |-> 0, moved |-> FALSE]

Seen(pc) == [pc |-> pc, gen |-> lock.gen, beat |-> lock.beat]
Same(p)  == lock.gen = p.gen /\ lock.rec = p.gen /\ lock.beat = p.beat
Delete(p) == lock' = Free /\ cut' = [gen |-> lock.gen, read |-> p.gen, moved |-> lock.beat # p.beat]
Drop(who) == claim' = IF claim.by = who THEN None ELSE claim

BeatRead ==
  /\ beater.pc = "idle" /\ lock.gen = 1 /\ Fault # "reaplate"
  /\ beater' = Seen("write")
  /\ UNCHANGED <<lock, claim, giver, taker, plain, reaper, cut>>

BeatWrite ==
  /\ beater.pc = "write" /\ beater' = [beater EXCEPT !.pc = "end"]
  /\ lock' = IF lock.gen # 0 /\ (Fault = "beat" \/ lock.gen = beater.gen)
             THEN [lock EXCEPT !.rec = beater.gen, !.beat = @ + 1] ELSE lock
  /\ UNCHANGED <<claim, giver, taker, plain, reaper, cut>>

GiveRead ==
  /\ giver.pc = "idle" /\ lock.gen = 1 /\ lock.rec = 1
  /\ giver' = Seen("claim")
  /\ UNCHANGED <<lock, claim, beater, taker, plain, reaper, cut>>

GiveClaim ==
  /\ giver.pc = "claim"
  /\ IF claim.by = "none"
     THEN claim' = [by |-> "give", old |-> FALSE] /\ giver' = [giver EXCEPT !.pc = "check"]
     ELSE claim' = claim /\ giver' = [giver EXCEPT !.pc = "end"]
  /\ UNCHANGED <<lock, beater, taker, plain, reaper, cut>>

GiveCheck ==
  /\ giver.pc = "check"
  /\ giver' = [giver EXCEPT !.pc = IF Fault = "give" \/ lock.gen = giver.gen THEN "remove" ELSE "drop"]
  /\ UNCHANGED <<lock, claim, beater, taker, plain, reaper, cut>>

GiveRemove ==
  /\ giver.pc = "remove" /\ giver' = [giver EXCEPT !.pc = "drop"]
  /\ lock' = Free /\ cut' = [gen |-> lock.gen, read |-> giver.gen, moved |-> FALSE]
  /\ UNCHANGED <<claim, beater, taker, plain, reaper>>

GiveDrop ==
  /\ giver.pc = "drop" /\ giver' = [giver EXCEPT !.pc = "end"] /\ Drop("give")
  /\ UNCHANGED <<lock, beater, taker, plain, reaper, cut>>

TakeRead ==
  /\ taker.pc = "idle" /\ lock.gen = 1 /\ taker' = Seen("claim")
  /\ UNCHANGED <<lock, claim, beater, giver, plain, reaper, cut>>

TakeClaim ==
  /\ taker.pc = "claim"
  /\ IF claim.by = "none" \/ (claim.old /\ (Fault = "expire" \/ claim.by # "give"))
     THEN claim' = [by |-> "take", old |-> FALSE] /\ taker' = [taker EXCEPT !.pc = "check"]
     ELSE claim' = claim /\ taker' = [taker EXCEPT !.pc = "end"]
  /\ UNCHANGED <<lock, beater, giver, plain, reaper, cut>>

TakeCheck ==
  /\ taker.pc = "check"
  /\ taker' = [taker EXCEPT !.pc = IF Same(taker) /\ claim.by = "take" THEN "remove" ELSE "drop"]
  /\ UNCHANGED <<lock, claim, beater, giver, plain, reaper, cut>>

TakeRemove ==
  /\ taker.pc = "remove"
  /\ IF claim.by = "take" /\ lock.gen = taker.gen /\ (Fault = "life" \/ Same(taker))
     THEN Delete(taker) /\ taker' = [taker EXCEPT !.pc = "publish"]
     ELSE UNCHANGED <<lock, cut>> /\ taker' = [taker EXCEPT !.pc = "drop"]
  /\ UNCHANGED <<claim, beater, giver, plain, reaper>>

TakePublish ==
  /\ taker.pc = "publish" /\ taker' = [taker EXCEPT !.pc = "drop"]
  /\ lock' = IF lock.gen = 0 THEN [gen |-> 2, rec |-> 2, beat |-> 0] ELSE lock
  /\ UNCHANGED <<claim, beater, giver, plain, reaper, cut>>

TakeDrop ==
  /\ taker.pc = "drop" /\ taker' = [taker EXCEPT !.pc = "end"] /\ Drop("take")
  /\ UNCHANGED <<lock, beater, giver, plain, reaper, cut>>

Plain ==
  /\ plain.pc = "idle" /\ lock.gen = 0 /\ plain' = [plain EXCEPT !.pc = "end"]
  /\ lock' = [gen |-> 3, rec |-> 3, beat |-> 0]
  /\ UNCHANGED <<claim, beater, giver, taker, reaper, cut>>

ReapRead ==
  /\ reaper.pc = "idle" /\ lock.gen = 1 /\ reaper' = Seen("claim")
  /\ UNCHANGED <<lock, claim, beater, giver, taker, plain, cut>>

ReapClaim ==
  /\ reaper.pc = "claim"
  /\ IF claim.by = "none"
     THEN claim' = [by |-> "reap", old |-> FALSE] /\ reaper' = [reaper EXCEPT !.pc = "check"]
     ELSE claim' = claim /\ reaper' = [reaper EXCEPT !.pc = "end"]
  /\ UNCHANGED <<lock, beater, giver, taker, plain, cut>>

ReapCheck ==
  /\ reaper.pc = "check"
  /\ reaper' = [reaper EXCEPT !.pc = IF Same(reaper) THEN "remove" ELSE "drop"]
  /\ UNCHANGED <<lock, claim, beater, giver, taker, plain, cut>>

ReapRemove ==
  /\ reaper.pc = "remove" /\ reaper' = [reaper EXCEPT !.pc = "drop"]
  /\ IF Fault \in {"reap", "reaplate"} \/ (claim.by = "reap" /\ Same(reaper))
     THEN Delete(reaper) ELSE UNCHANGED <<lock, cut>>
  /\ UNCHANGED <<claim, beater, giver, taker, plain>>

ReapDrop ==
  /\ reaper.pc = "drop" /\ reaper' = [reaper EXCEPT !.pc = "end"] /\ Drop("reap")
  /\ UNCHANGED <<lock, beater, giver, taker, plain, cut>>

Age ==
  /\ claim.by # "none" /\ ~claim.old /\ claim' = [claim EXCEPT !.old = TRUE]
  /\ UNCHANGED <<lock, beater, giver, taker, plain, reaper, cut>>

Next ==
  \/ BeatRead \/ BeatWrite
  \/ GiveRead \/ GiveClaim \/ GiveCheck \/ GiveRemove \/ GiveDrop
  \/ TakeRead \/ TakeClaim \/ TakeCheck \/ TakeRemove \/ TakePublish \/ TakeDrop
  \/ Plain
  \/ ReapRead \/ ReapClaim \/ ReapCheck \/ ReapRemove \/ ReapDrop
  \/ Age

Spec == Init /\ [][Next]_vars

OnlyWhatWasRead == cut.gen \in {0, cut.read}
SignOfLife      == cut.gen = cut.read => ~cut.moved
RecordFits      == lock.rec = lock.gen
=============================================================================
