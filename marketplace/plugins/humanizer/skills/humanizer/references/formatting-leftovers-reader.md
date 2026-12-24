# Patterns §19-§26: formatting, leftovers and wrong reader

## Contents

- D. Formatting by rule
  - 19. Bold as decoration
  - 20. Decorative headings
  - 21. Curly quotation marks
- E. Leftovers from the chat and the draft
  - 22. Chatbot residue
  - 23. Knowledge-limit disclaimers and guesses
  - 24. A heading repeated in the first sentence
  - 25. Writing about the document instead of its subject
- F. Writing for the wrong reader
  - 26. Re-explaining what the reader knows

## D. Formatting by rule

Templates and visual editors also produce clean formatting. The tell is decoration on every item.

### 19. Bold as decoration

**Problem:** Words are bolded without a reason, and vertical lists give every item a bold label and a colon. Remove the bold. Turn a labeled list into prose when the labels carry no information of their own.

**Before:**
> It blends **OKRs (Objectives and Key Results)**, **KPIs (Key Performance Indicators)**, and visual strategy tools such as the **Business Model Canvas (BMC)** and **Balanced Scorecard (BSC)**.

**After:**
> It blends OKRs, KPIs, and visual strategy tools like the Business Model Canvas and Balanced Scorecard.

**Before (labeled list):**
> - **User Experience:** The user experience has been significantly improved with a new interface.
> - **Performance:** Performance has been enhanced through optimized algorithms.
> - **Security:** Security has been strengthened with end-to-end encryption.

**After:**
> The update adds a new interface, faster algorithms, and end-to-end encryption.

### 20. Decorative headings

**Problem:** Headings capitalize every main word, and headings or list items carry emojis or arrows (→) as decoration. A horizontal rule sits between every section, or the document opens with a top-level heading that repeats its own title. A heading written for effect ("The decision, on one screen") should name what the section holds ("How the six options compare"). Use sentence case, remove the decoration and the rules, and let the title stand once.

**Before:**
> ## Strategic Negotiations And Global Partnerships

**After:**
> ## Strategic negotiations and global partnerships

**Before (emojis):**
> 🚀 **Launch Phase:** The product launches in Q3
> 💡 **Key Insight:** Users prefer simplicity

**After:**
> The product launches in Q3. Users prefer simplicity.

### 21. Curly quotation marks

**Problem:** Curly quotes (“...”) appear where the writer or target format uses straight quotes ("..."). Most editors auto-curl, so this is *weak alone*.

**Before:**
> He said “the project is on track” but others disagreed.

**After:**
> He said "the project is on track" but others disagreed.

## E. Leftovers from the chat and the draft

Remove these outright.

### 22. Chatbot residue

**Watch for:** I hope this helps, Of course!, Certainly!, Great question!, You're absolutely right, Would you like..., Want me to...?, Should I continue?, let me know, here is a...

**Problem:** A chatbot's greeting, praise, offer, or closing remains in text that should stand on its own. It is the clearest tell in this list and the easiest to miss when it wraps real content. Remove the wrapper and keep the content.

**Before:**
> Great question! Here is an overview of the French Revolution. It began in 1789 when a financial crisis and food shortages led to widespread unrest. I hope this helps! Let me know if you'd like me to expand on any section.

**After:**
> The French Revolution began in 1789 when a financial crisis and food shortages led to widespread unrest.

### 23. Knowledge-limit disclaimers and guesses

**Watch for:** as of [date], up to my last training update, while specific details are limited, based on available information, not publicly available, not widely documented or disclosed, in the provided or available sources, maintains a low profile, keeps personal details private, likely [grew up, studied, began], it is believed that

**Problem:** The text mentions where the model's knowledge ends, or admits it found no source and then fills the gap with a plausible guess. State what the source does not show, or cut the sentence.

**Before (cutoff disclaimer):**
> While specific details about the company's founding are not extensively documented in readily available sources, it appears to have been established sometime in the 1990s.

**After:**
> The sources do not give the company's founding date. (Or cut the sentence.)

**Before (guess):**
> Information about her early life is not publicly available, suggesting she maintains a low profile. She likely grew up in a middle-class household, which shaped her later interest in education reform.

**After:**
> The sources say nothing about her early life. (Or omit the section.)

### 24. A heading repeated in the first sentence

**Problem:** A heading is followed by a one-line paragraph that restates it before the real content begins. Remove the repeated sentence.

**Before:**
> ## Performance
>
> Speed matters.
>
> When users hit a slow page, they leave.

**After:**
> ## Performance
>
> When users hit a slow page, they leave.

### 25. Writing about the document instead of its subject

**Watch for:** what the text replaced ("was added to replace"); how it was assembled or sourced ("generated from", "compiled from", "anything unconfirmed is flagged rather than guessed"); a legend, layout, or order the reader can already see ("the table below compares", "this section is organized by owner").

**Problem:** The text describes itself instead of its subject. Mention a previous version only in change logs, release notes, migration guides, and other documents about change. Keep a source credit the reader can follow; cut the account of how you worked. Keep a caveat that changes what the reader should do. State a convention only when the reader cannot infer it, and state it once. A single description of the page is *weak alone*.

**Before:**
> This function was added to replace the previous approach of iterating through all items, which caused O(n²) performance.

**After:**
> This function uses a hash map for O(1) lookups, avoiding the O(n²) cost of iterating through every item.

**Before (method narration):**
> The figures below are drawn from each vendor's published pricing; anything we could not confirm is flagged rather than guessed.

**After:**
> Prices are each vendor's published rate. Two vendors publish nothing; call them.

## F. Writing for the wrong reader

A model writes for a reader who shares no context, because that fits the widest range of cases. A reply in a thread has a reader who already knows the background. Act on this pattern when you can see the surrounding conversation or when the text is clearly a reply; otherwise ask or leave it alone.

### 26. Re-explaining what the reader knows

**Watch for:** a short reply that restates the problem, walks through the diagnosis, and lays out the evidence before it reaches the decision; a query, command, or set of numbers included to prove a plan will work; background the other person wrote or already agreed to; the answer itself sitting in the last line.

**Problem:** In a reply the reader already has the context, so rebuilding it adds nothing and buries the point. Lead with the decision and keep only the reasoning that would change whether the reader agrees: usually one fact they lack and any link they need to act. Leave the diagnosis and the proof for the ticket or document that follows; a reviewer raising a topic is not asking for the full write-up. Each sentence can read fine on its own, so this survives sentence-level cleanup.

**Before:**
> Yeah, you're right, this works around the issue rather than fixing it. The real fix is in `MergeService`: when we move a child under a new parent, it should update `pipeline_id` along with `parent_id`. We can backfill the bad rows from the audit log with `Change.where(field: "pipeline_id", source: "merge")`. I checked QA: 123 past merges, only 6 rows wrong now, so the cleanup is small.
>
> Since `MergeService` is shared and not specific to this account, I'd rather open a separate ticket than widen this PR. The fallback here is fine to keep until then.

**After:**
> Agreed, this is a workaround. I'd rather keep this PR account-specific and open a separate ticket for the `MergeService` fix and the backfill.
>
> `MergeService` is shared code, so fixing it here means checking the merge flow for every account and backfilling the rows that are already wrong.
