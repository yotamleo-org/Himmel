This skill's steps are in `{source}`, a path from the repository root. Read that file whole and follow it. It was written for Claude Code; in any other harness read it this way:
- The arguments placeholder in its steps stands for the text the user gave after the skill's name.
- A line that holds `!` followed by a backticked command is context Claude Code ran before the steps: run that command yourself first.
- `run_in_background: true` means start the command as a background job and wait for it to finish.
- A step may name a Claude Code tool you do not have. Antigravity: `Read`/`Edit`/`Write`/`Bash` are `read_file`/`edit_file`/`write_file`/`run_command`, `Agent` is `invoke_subagent`, `TaskStop` is `manage_task`. Otherwise do the step yourself. For `AskUserQuestion`, a worker asks its chief, never the user; any other session asks in plain text. Never skip a check or gate the step runs.
- `$CLAUDE_PROJECT_DIR` is the repository root. `$HIMMEL_REPO` is the himmel primary checkout; a step that needs it set and finds it unset stops as that step says.
