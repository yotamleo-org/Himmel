# Decision 3124: Himmel drops Bitbucket

## Context

Himmel could open, check and merge pull requests on Bitbucket Cloud, with a command line tool of its own, a second backend of the Git host layer and settings for the sign-in. Nobody asked for it, nobody is known to use it, and its tests ran against invented answers because there was no account to record from.

## Decision

- Himmel works with GitHub, with local git and with no Git host at all.
- The Bitbucket tool, its backend, its settings, its tests and its pages leave the repository.
- A project at bitbucket.org is treated like a project at any other host Himmel does not know.
- A project that still has `FORGE=bitbucket` or `himmel.forge=bitbucket` gets one sentence that says the setting is ignored and how to remove it. The project is then handled as if the setting were not there.
- A Bitbucket token that is still stored goes on being hidden like every other secret.

## Consequences

- Links to bitbucket.org that are saved in Luna become ordinary pages.
- It can come back. Commit `ddc6c31e3d9f596ca203756bccfee28a373e108e` of main has all of it: `scripts/bitbucket/`, `scripts/lib/forge-bitbucket.sh`, the branches in the Git host layer and the GitHub plugin, the settings and the tests.
