# Profiles explained

A profile is a ready-made kind of session, for example "design" or "code review".
It decides which plugins, skills and tool servers (MCP) the session starts with, and which
tools are taken away.
It names no model: you choose the model and the effort when you start. Effort is how hard the model
thinks; higher is slower and costs more.

**You don't have to pick a profile for ordinary work.** A plain `claude`, `codex` or Antigravity
session works with the Himmel setup you installed. Pick a profile when a job needs tools that your
normal session doesn't load, or when you want a session with as little loaded as possible.

Profiles exist for three vendors, and the lists are not equal. Most are for Claude Code.
Antigravity has fewer, and Codex has two, both for design.

## Which profile for which job

Every Claude profile except `operator` starts with Himmel's own plugins: handover, himmel-ops and
the search plugin.
Many also have `lean-skills`: skills for planning, finding bugs and reviewing.
The tables list what else comes on top. "All three" means Claude, Codex and Antigravity.

### Everyday and code

| Profile | What it is for | What is special about it | Vendor |
|---|---|---|---|
| `user` | Your own everyday session | The same plugins as the `lean` plugin set: planning skills and library docs | Claude |
| `bare` | The smallest session | Himmel's own plugins and no others. Your own tool servers still load | Claude |
| `code` | Coding with language support | TypeScript and Python language servers, a code simplifier. The language servers must be installed on your computer | Claude |
| `code-ui` | Work on a user interface | A browser the agent can drive | Claude |

### Pages, pictures and slides

| Profile | What it is for | What is special about it | Vendor |
|---|---|---|---|
| `design` | Web pages, interfaces, brand and visual design | The main design skills | All three |
| `creative` | Art direction: pictures, motion, 3D, slides | The design skills plus motion, 3D, pictures, diagrams and slides. Codex and Antigravity get a smaller selection | All three |
| `design-motion` | Animation | Motion and animation skills | Claude |
| `design-3d` | 3D scenes | three.js skills | Claude |
| `design-imagegen` | Generated pictures and video | Image and video skills, and general design skills. Generating needs your own account with the image service | Claude |
| `design-diagram` | Diagrams | Skills for diagrams and visual plans | Claude |
| `design-slides` | Slide decks | Slide skills | Claude |
| `design-a11y` | Accessibility and polish | Platform design guides | Claude |
| `design-reference` | Looking for a style | Collections of design examples | Claude |
| `design-trial` | An experiment | One design skill on trial | Claude |

The `design-…` add-ons don't include all the skills of `design`. If you want several at once, take `creative`.

### Reading and reviewing

| Profile | What it is for | What is special about it | Vendor |
|---|---|---|---|
| `auditor` | Reading code and answering questions about it | Search in notes and docs. The tools for editing files are taken away; it can still run commands | Claude |
| `lane-review` | Reviewing a change | May run Himmel's review, test and merge scripts without asking | Claude |

### A chief and its workers

A chief is a session that leads others: it hands out work and merges it. You start the chief yourself:
[running a chief](handover/running-a-chief.md). It picks the other profiles in this table for its workers.

| Profile | What it is for | Vendor |
|---|---|---|
| `chief` | Leading a team of workers | Claude, Antigravity |
| `worker-impl` | Building, fixing and testing code | Claude |
| `worker` | Building, planning, reviewing and research | Antigravity |
| `worker-docs` | Plans and documents | Claude, Antigravity |
| `worker-eval` | Measuring and comparing | Claude, Antigravity |
| `worker-e2e` | Checking in a real browser | Claude |
| `worker-vm` | Checking on a test machine | Claude, Antigravity |
| `worker-gcp` | Checking on Google Cloud | Claude, Antigravity |
| `lane-impl` | Building one handed-out piece | Claude, Antigravity |
| `lane-content` | Working on the notes vault | Claude, Antigravity |

The `worker-…` profiles for Claude have no tools for asking you questions or for scheduling jobs, because
nobody sits in front of them.

Some profiles have no entry of their own in T3 Code, because another entry does their work: Claude's
`worker-eval`, `worker-gcp`, `worker-bus` and `worker-docs` use `worker-impl`. On Antigravity `worker` replaces
`lane-impl`, `lane-content`, `code-ui` and all the other `worker-…` profiles, for work that needs no browser tool:
it has none, so use Claude's `code-ui` for that. Others have no entry because nobody
started them from the list: Claude's `bare`, `code`, `lane-content`, `chief-relay` and its `design-…` add-ons,
Antigravity's three `design-…` add-ons, the add-on profiles generated for Codex, and `operator`.
In a terminal every Claude profile works as before.

### Used by Himmel itself

You don't need to choose these. They are listed so that you know a name when you see it.

| Profile | What it is for | Vendor |
|---|---|---|
| `console-judge` | Judges a pull request | Claude |
| `release-manager` | Prepares a release in Jira | Claude |
| `signer` | Approves the written design of a change before it is built | Claude |
| `readiness` | A locked-down check with two tools | Claude |
| `telegram` | The session that answers on Telegram | Claude |
| `maintainer-hooks` | Work on Himmel's own guard files. Only you or a chief can start it | Claude |
| `operator` | A normal Claude session without profile settings. In T3 Code that is the built-in Claude entry | Claude |
| `worker-bus` | For the message bus between sessions, not needed for normal work | Claude, Antigravity |
| `chief-relay`, `t3-relay` | For the message bus between sessions, not needed for normal work | Claude |

## Start a session with a profile

### Claude Code, in a terminal

Go to your project and start Claude with the profile's settings. Replace `~/himmel` if your Himmel
folder is somewhere else, and `design` with the profile you want:

```bash
claude --settings "$(bash ~/himmel/scripts/lanes/profile-settings.sh design)"
```

Claude starts as usual. `/plugin` shows the plugins of the profile as enabled. A plugin that isn't
installed on your computer stays missing, and the session starts without it.

Some profiles also bring tool servers. This prints the full start line of a profile, here `auditor`:

```bash
bash ~/himmel/scripts/lanes/profiles.sh show auditor --kind launch
```

Copy the command after `launch line`. In it, change each `scripts/` to `~/himmel/scripts/`. Then run it in your project.

If the terminal shows an error that starts with `profile-settings:`, the profile wasn't loaded, for
example because its name is misspelled. Close that session and correct the command.

A chief that needs two or more profiles in one session makes it from them, and says why:

```bash
node ~/himmel/scripts/lanes/compose-profile.mjs --parts worker-impl,design-motion --reason "why this task needs both"
```

It prints the settings file it wrote. The result has no right that none of the parts has, and keeps every
limit they have. Profiles for leading, judging or approving work, and the ones that carry a special
grant, can't be parts. Each request is noted in `~/.himmel/log/composed-profiles.jsonl`.

To give the made profile an entry in T3 Code, the update program takes the same two things:

```bash
bash ~/himmel/scripts/t3/provider-instances.sh --apply --compose worker-impl,design-motion \
  --reason "why this task needs both" --settings-file ~/.t3/userdata/settings.json
```

It writes that one entry, named `claudeAgent_x-…`, and changes no other. An agent can run this only
once Himmel's switch-off of the guard on T3 Code's settings file is in place; you can run it today.

### T3 Code: Claude, Codex and Antigravity

In T3 Code each profile is one entry in the provider list, for example "Claude (design …)". Choose it
when you start a thread. The profiles without an entry are named [above](#a-chief-and-its-workers), and
`maintainer-hooks` has none either until you ask for it. Codex and Antigravity profiles exist only here: a plain `codex` or
Antigravity session in a terminal has no profile.

If you installed Himmel into single projects, its entries are not in T3 Code: an update leaves the menu as it is until
you ask for them. If the entries are missing, set them up once, from the Himmel folder:

1. For Antigravity, before the Codex step. Sign in to the plain Antigravity entry in T3 Code first, because
   the profiles share its sign-in: `bash scripts/t3/antigravity-profiles.sh --apply`
2. For Codex: `bash scripts/codex/codex-profiles.sh --apply`
3. For all vendors: `bash scripts/himmel-update.sh --only t3_providers`

You can run step 3 while sessions work in T3 Code. A profile with a working session keeps its old entry
and waits; the other profiles are written.

Step 3 adds the entries to T3 Code. Its last table shows `t3_providers` with `updated`, or `up-to-date` when
nothing was missing. `waiting` means that a changed profile has a working session, or that the state of
T3 Code can't be read; the table gives the reason. The next update tries again, or run step 3 again when the
session has ended. The command printed there applies the rest at once and closes those sessions.

New Codex roles share the sign-in of plain Codex. Signing out of one signs out all roles that share that home.
If those roles ask for a sign-in at once, sign in to plain Codex once.
Older entries that still have their own Codex home keep their separate sign-in.
If step 1 printed `NOLOGIN`, sign in to the plain Antigravity entry and run step 1 again.

If you have limited which entries agents may start (`t3.instance_narrow` in `~/.himmel/config.json`), add
the ids that step 3 prints, for example `claudeAgent_design`. Without such a list there is nothing to do.

## Change a profile

On your computer you can change only a profile's context mode, `standard` or `1m`. Plugins, tool servers and the
tools taken away can't be changed. Codex and Antigravity profiles can't be changed there at all.

Himmel sets no size at which a session shortens its history (compacting) or stops: each model does that where its
provider says. A size that an older version let you put into this file is ignored, with a warning.

Put the change into `~/.himmel/plugin-profiles.local.json`:

```json
{ "profiles": { "worker-impl": { "contextMode": "1m" } } }
```

It counts for workers that a chief starts in a terminal. It doesn't change a session you start
yourself with the command above.

Himmel refuses the file when it has a mistake: an unknown profile, another field, or another value.
Workers that a chief starts in a terminal then don't start until the file is right. Sessions that you
start with the command above or in T3 Code start all the same.

Check it from the Himmel folder. A correct file gives `plugin-profiles: registry valid`; otherwise the
message names the mistake:

```bash
node scripts/lanes/plugin-profiles.mjs --validate
```

All fields and their limits: [lane-calibration.md](internals/lane-calibration.md).

## Add your own profile

That isn't possible without changing Himmel itself. You can ask for one in an
[issue](https://github.com/yotamleo-org/Himmel/issues), or send a change:

- Claude: `scripts/lanes/plugin-profiles.json`
- Codex: `scripts/codex/codex-profiles.json`, based on an Antigravity profile
- Antigravity: `scripts/t3/antigravity-profiles.json`, based on Claude profiles

For a new Claude profile, first record in `scripts/lanes/profile-matrix.json` whether Antigravity and Codex
get it too. Then rebuild the two generated pages with `bash scripts/docs/gen-profiles-catalog.sh` and
`node scripts/lanes/profile-matrix.mjs --write`. `bash scripts/docs/test-profiles-catalog.sh` checks the
first one. How to send a change: [contributing.md](contributing.md).

## Easily mixed up

- **Profile:** what one session starts with. This page.
- **Plugin set:** which plugins your ordinary Claude sessions load, lean or full. You change it with
  [`himmelctl profile`](himmelctl.md#profile). It isn't part of a profile.
- **Install answers:** what the installer asked you and saved. The installer calls its starting points
  [install profiles](setup/profiles/README.md).
- **Helper agent:** a small assistant that a Claude session starts for one task. Each one has a fixed
  model. They are listed in the [profiles catalog](profiles-catalog.md) as `agent`.

Every profile with its exact plugins: [profiles catalog](profiles-catalog.md). Which Claude profile has a counterpart
elsewhere, and what is missing there: [profile matrix](profiles-matrix.md).
