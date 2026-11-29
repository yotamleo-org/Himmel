# Ship loop: an operator reply that says yes but argues no is read back before the chief acts on it

Impact
When the operator answers a question with a reply that starts with "yes" but argues the opposite, the chief no longer acts on the wrong reading; it reads his answer back to him first. Today the chief can take the leading word as the decision: on 2026-11-28 it signed a design on a "yes" the operator meant as "no".
What
An operator reply to an open ask whose words point both ways (a yes or no word plus a clause that argues the other way, or a reply that does not plainly accept the recommended answer) is marked as needing a read-back. The chief's waiter shows that mark on the wake line, and nothing that acts on that ask (a signature, a GO, a ruling record) runs until the chief has sent a one-line read-back and the operator has confirmed it.
Why
Chief FK misread the operator's Telegram reply "Yes we should verify as part of completion of the work" to the HIMMEL-11764 Q-A1 ask as a yes, recorded decision 1668 as yes and signed O-v1.1.3-1384; the operator then wrote "i answered no?". The Telegram route already tags a numbered answer that could match two asks (ambiguous-answer=); there is no check on the polarity of the words, so a mixed reply reaches the chief as plain text with full operator authority.
Plan
1. Investigate where operator replies to an ask reach the chief (the chief-wait.sh WAKE telegram render, inbox-follow.sh, the ask-mirror posted files) and pick the one point every reply passes; scripts/telegram/ is owned by the Telegram groups session, so prefer a chief-kit point and send the chief a FINDING before touching scripts/telegram/.
2. Add a small classifier that marks a reply mixed: a leading yes/no word with a contrary clause (no/not/should/instead/but/rather/"we said"), or a question mark on a yes/no answer; keep it conservative, false marks are cheap, misses are not.
3. Render the mark on the wake line as READ-BACK-OWED with the ask key and the reply text, and record it so the chief's signing and GO helpers refuse to act on that ask until a read-back confirmation is recorded.
4. Document the read-back step in the chief sections (how to send it, how the confirmation is recorded).
DoD
- A RED row: the 2026-11-28 reply "Yes we should verify as part of completion of the work" to a yes/no ask is marked READ-BACK-OWED; it fails at base.
- Negative controls: "yes", "yes merge it", "1 yes 2 no" and "recommended" are not marked.
- A signing or GO helper invoked on an ask with an open READ-BACK-OWED mark refuses with a message naming the read-back; it passes once the confirmation is recorded.
- The chief section that covers operator replies names the read-back step.
Proof
The RED row and its negative controls in the chosen suite, plus one live run: a test reply in the chief inbox shows READ-BACK-OWED on the next wake.
Agent detail
Writes: decided in Plan step 1 and confirmed with the chief before editing (expected under scripts/handover/chief-kit/ plus its suite and one docs/handover/chief-sections/ page; scripts/telegram/ only by chief ruling). Contract: no. Suites: the suite of each changed file. Source: chief FK mistake on 2026-11-28 (decision 1668, signature O-v1.1.3-1384 held).

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/handover/chief-kit/test-inbox-follow.sh`
- `scripts/handover/chief-kit/test-reply-readback.sh`

The checks it must pass include:

- `scripts/handover/chief-kit/test-inbox-follow.sh`: (r) the mixed reply is delivered, then marked READ-BACK-OWED for ask 4, the plain one is not
- `scripts/handover/chief-kit/test-inbox-follow.sh`: (r) the mark is recorded beside the inbox
- `scripts/handover/chief-kit/test-inbox-follow.sh`: (r) a re-arm replays neither the line nor the mark
- `scripts/handover/chief-kit/test-inbox-follow.sh`: (r) --wake emits only its envelope and records no mark
- `scripts/handover/chief-kit/test-reply-readback.sh`: 2026-11-28 'Yes we should verify as part of completion of the work' is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: a yes with a question mark is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: a yes with 'but' is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: a no that argues for it is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: a yes with a contraction is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: control: 'yes' is not mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: control: 'yes merge it' is not mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: control: '1 yes 2 no' is not mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: control: 'recommended' is not mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: control: a plain 'no' is not mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: a reply with no words is not mixed and prints no error
- `scripts/handover/chief-kit/test-reply-readback.sh`: scan renders READ-BACK-OWED with the ask key and the reply text
- `scripts/handover/chief-kit/test-reply-readback.sh`: a replayed line (same offset) is recorded once
- `scripts/handover/chief-kit/test-reply-readback.sh`: an unbound reply keys the ask by reply_to
- `scripts/handover/chief-kit/test-reply-readback.sh`: a plain answer renders nothing
- `scripts/handover/chief-kit/test-reply-readback.sh`: a plain answer records nothing
- `scripts/handover/chief-kit/test-reply-readback.sh`: a non-telegram line renders nothing
- `scripts/handover/chief-kit/test-reply-readback.sh`: an answers= inside the quote does not bind the ask
- `scripts/handover/chief-kit/test-reply-readback.sh`: a leading no then a yes word is mixed
- `scripts/handover/chief-kit/test-reply-readback.sh`: an unrecordable mark still prints, as rb=unrecorded, and scan fails
- `scripts/handover/chief-kit/test-reply-readback.sh`: open fails when the mark file cannot be read
- `scripts/handover/chief-kit/test-reply-readback.sh`: open lists both marks
- `scripts/handover/chief-kit/test-reply-readback.sh`: the refusal names the read-back
- `scripts/handover/chief-kit/test-reply-readback.sh`: confirm without --words is a usage error
- `scripts/handover/chief-kit/test-reply-readback.sh`: confirm of an unknown mark fails
- `scripts/handover/chief-kit/test-reply-readback.sh`: confirm of a non-canonical id is a usage error
- `scripts/handover/chief-kit/test-reply-readback.sh`: confirm records the operator's words
- `scripts/handover/chief-kit/test-reply-readback.sh`: check still refuses while rb=2 is open
- `scripts/handover/chief-kit/test-reply-readback.sh`: a second confirm of a closed mark fails
- `scripts/handover/chief-kit/test-reply-readback.sh`: open lists nothing once confirmed
- `scripts/handover/chief-kit/test-reply-readback.sh`: check passes on an inbox with no marks

Run the tests you touch before you finish. Report what you changed and what you checked.
