# Builder Check Prompt

Dispatch a fresh general-purpose subagent with this prompt once the
written design exists. Fill in the domain (e.g. software development
or event planning) and the document path.

```
ROUTE: critic-spec

Read [DOCUMENT_PATH] and check whether it gives enough detail to plan
the work in [DOMAIN]. The author is unavailable for questions.

Report only the questions you'd still need answered before you could plan
this well: places where you'd have to guess and a wrong guess would
matter. For each, give the question and why the answer changes the plan.
Rank them by importance.

Skip anything the document explicitly leaves to the builder, and anything
you could reasonably decide yourself. Skip nitpicks about wording.

If nothing important is left, say "nothing important left".
```
