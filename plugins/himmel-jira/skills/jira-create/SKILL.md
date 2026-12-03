---
name: jira-create
description: File a new Jira ticket. Use when asked to "file a jira for X" or "create a bug ticket". Not GitHub PRs or issues.
---

Parse the user's request for type (Story/Bug/Task/Epic) and title; ask in plain text if either is unclear. Run the first block with the type in place of `"$1"`; it lists the type's required fields. If a required field is missing from the user's request, ask for it in plain text. Then run the second block with the type, the title and the other flags in place of `"$1"`, `"$2"` and `"${@:3}"`.

```bash
node <himmel>/plugins/himmel-jira/lib/check-required.mjs --type "$1"
```

```bash
himmel-run jira \
  --summary-regex '^Created ([A-Z]+-\d+)' \
  --on-stderr-match 'field .* is required' \
  --then-cmd-json '["node","'"<himmel>"'/plugins/himmel-jira/lib/init-cli.mjs","--discover"]' \
  -- node <himmel>/scripts/jira/dist/index.js create --type "$1" --title "$2" "${@:3}"
```

Positionals: `"$1"` is the issue type, `"$2"` is the title and `"${@:3}"` is the other flags (`--parent KEY`, `--desc "..."` or `--desc-file`, `--attach <path>`), each its own word. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

Running the part after `--` alone loses the re-discover that `--then-cmd-json` runs when a field is missing; run `node "<himmel>/plugins/himmel-jira/lib/init-cli.mjs" --discover` by hand then.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-create.md`: read it before running the block.
