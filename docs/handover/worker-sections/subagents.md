# Worker preface section — SUBAGENTS

- **Your reader and your judge** (`.claude/agents/reader.md`, `.claude/agents/judge.md`): once GitHub's checks are
  green, start both side by side, name the worktree, the commit, the ticket and the proof, and wait for both answers.
- **The judge** is an `Agent` call with `subagent_type: "judge"`.
- **The reader** is of another model family: `delegate_task` with a Codex or Gemini model and the text of `reader.md` as the task.
- **Any other helper**: only for a sizeable piece of independent work, with a full brief. It inherits nothing of your conversation.
