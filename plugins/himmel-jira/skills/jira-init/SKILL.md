---
name: jira-init
description: Bootstrap Jira auth and the metadata cache. Use when asked to "set up jira" or "init jira". Not routine Jira ops or GitHub setup.
---

# jira-init

The user wants to bootstrap the himmel-jira plugin (auth + metadata cache).

This skill never asks for a secret. If the Jira keys are not set yet, tell the user:

Set `JIRA_EMAIL`, `JIRA_API_TOKEN` and `JIRA_BASE_URL` yourself, in the keyring or in `.env`.

Once they are set, run `node "<himmel>/plugins/himmel-jira/lib/init-cli.mjs" --discover`. It discovers the project(s) from `JIRA_PROJECT_KEY` and writes the metadata cache; with no project configured it exits 2 with a hint. Output the single one-line summary it prints.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.
