# Secrets: storage, references and intake

This page is the contract for how a secret reaches the station and how the config UI
reports it. The tool is `scripts/lib/himmel-secrets`; its header lists every verb.

## Where a secret lives

The OS keyring (libsecret via `secret-tool`) is the store. A `.env` file is the
fallback layer, and `HIMMEL_SECRETS_KEYRING=off` skips the keyring. A value is printed
only by `himmel-secrets get` and handed to a child only by `himmel-secrets exec`.

A variable in the environment wins over the keyring. A terminal opened before a secret was
changed or moved can therefore still use the old value: the health check (`C75-secrets`) names
each secret whose value in the environment differs from the one in the keyring, never a value.

## Slot names

A slot name is letters, digits and `_` only. A name containing `/`, `\`, `..` or a NUL
byte is refused with exit 2 before any backend (keyring, file or `op`) is called, so a
name can never be turned into a path or a lookup key for another store.

## Opt-in `op://` references

With `HIMMEL_SECRETS_OP=on`, a slot may hold a reference of the form
`op://vault/item/field` instead of a value. `himmel-secrets` resolves it through the
1Password CLI (`$OP_BIN`, default `op`); the secret stays in 1Password and is never
written to disk. With the switch off (the default) a reference is an ordinary string.

`himmel-secrets verify <NAME>` prints `ok <NAME> (<layer>)` and exits 0 when the name
resolves, or `unresolved <NAME>` and exits 1. It never prints the value.

The `op` call runs under `timeout`, so a hung or locked CLI cannot stall the caller
(`timeout 10` today). On macOS, `timeout` is not in the base system: install coreutils
or use the portable-timeout helper before relying on the `op` layer there.

## The config UI contract

The config UI never sends a secret value to the page.

- A read reports each secret as `status` plus `{ stored: true }` or `{ stored: false }`
  (`stored` is true when a usable value is held). The value itself is never in a
  response, an audit line or an error. Every other settings read is passed through the
  redactor, which also masks any value the server holds, a value on several lines both
  whole and line by line. The macOS Keychain prints a value holding a line break or another
  non-printable character as hex; the redactor then masks the hex and, when it is UTF-8 text, the decoded value.
- A partial save keeps what is stored. A write carries a real new value or nothing:
  a missing value, an empty value, an object such as `{ stored: true }` and a redacted
  placeholder (the redaction marker, a run of mask characters, `[stored]`) are all
  refused with 400 and the stored secret is untouched. Only `op: "remove"` clears one.

## Giving an agent a secret: out of band only

An agent never receives a secret as text.

Never paste a secret into a chat, a prompt, a ticket or Telegram: each of those is stored, indexed or forwarded.

- Inside T3 Code, the agent calls `request_secret`. It opens a private card; the value
  goes to a one-use reference or a file read only by the command that needs it.
- Outside T3 Code, the operator runs `himmel-secrets put <NAME>` in their own terminal
  and types the value there (`--stdin` for a piped value). The agent then uses the
  name, and checks it with `himmel-secrets verify <NAME>`.

## Letting an agent use a key without reading it

The operator approves one script for named keys at their own prompt:
`himmel-secrets approve-helper <NAME> <SCRIPT> --keys <KEY>[,<KEY>] [--ttl 12h]`. An agent
then runs `himmel-secrets run-helper <NAME>`; the script gets only those keys, and a script
changed after the approval is refused. `himmel-secrets list-helpers` shows the approvals and
`himmel-secrets revoke-helper <NAME>` ends one.

The approvals stand in `~/.himmel/approved-helpers.json`. `block-himmel-config-writes.sh`
refuses an agent that writes this file, approves or revokes a helper, or points
`himmel-secrets` at another list. It is a soft block like the rest of that check: a Bash
command is matched as text.
