# Decision 2143: himmel-core is written in Go

## Context

Wave 1 replaces the Node hook chain engine with one native binary, `himmel-core`, built for Linux x86_64, Linux arm64 and macOS arm64. Rust and Go were compared on one program that does the dispatcher's hot work: read the payload, run a literal prefilter and lazy regex compilation over 282 synthetic rules, parse the shell command, and insert one SQLite WAL `hook_runs` row. Each case ran 1,000 cold process starts and reports p50 / p95 / p99. The run was on the station at load average 23.5-27.7 on 24 cores, with module versions pinned and the Go image `golang:1.27.5-alpine`.

The first run's Go column is withdrawn: its harness named the output after the Rust binary, so the second Rust run overwrote the Go run's raw file. Those figures appear nowhere below, and the verdict is unchanged without them.

Measured results (rerun; times in ms):

| Criterion | Rust | Go | Winner |
|---|---|---|---|
| Cold start, noop | 0.35 / 0.56 / 0.90 (static musl) | 1.43 / 2.35 / 3.56 | Rust; both far under `node -e 0` (23.51 / 33.36 / 42.34) |
| Prefilter + lazy regex, short; long payload | 2.11 / 3.31 / 6.21; 1.17 / 1.49 / 1.85 (Aho-Corasick prefilter) | 1.89 / 2.95 / 4.10; 2.12 / 3.33 / 4.96 (282 `strings.Contains` calls, so an upper bound) | mixed; Go's tail is wider |
| Shell parse, short; long (with start) | 0.47 / 0.76 / 1.10; 0.53 / 0.79 / 1.14 | 1.50 / 2.17 / 2.59; 2.02 / 3.75 / 7.55 | Rust on time |
| Shell parse fidelity against today's shfmt oracle | `brush-parser` 0.5: one `CompleteCommand` where shfmt has three `Stmts`; no printer | `mvdan.cc/sh/v3` v3.15.0 is shfmt's own parser and printer; 0 of 16 awkward commands differ from shfmt v3.14.1 | Go |
| Regex engine | `regex` (linear time) | `regexp` (RE2, linear time); ERE patterns use `regexp.CompilePOSIX` | tie; neither yet compared with the guards' `grep -E` and bash `=~` (owed in W1-P1) |
| Insert, default open and close on exit | 8.4-12.2 p50 (r1, not rerun) | 10.62 / 16.28 / 20.31 (short) | neither; the cost is the checkpoint on close |
| Insert, no close (3DB contract) | not built | 4.52 / 7.27 / 11.56 (short); 8.10 / 11.98 / 15.34 (long, WAL grown to 18.3 MB) | the mechanism, not the language |
| 8 writers x 100 no-close inserts with a `mode=ro` reader | not run | 800/800 rows, 0 errors; writer 5.09 / 16.23 / 24.23; 157 reads, 0 failures | Go passes on Linux |
| SQLite driver | `rusqlite` bundled C (needs a C cross toolchain) | `modernc.org/sqlite` v1.64.0 (pure Go, CGO off) | Go for builds |
| Static Linux x86_64 | stock toolchain failed (`undefined reference to open64`); ok in `rust:alpine` (79 s) | ok, statically linked, 12 s | Go |
| Linux arm64 cross build | needs `cargo-zigbuild` or `cross` | ok from the same job, 10 s | Go |
| macOS arm64 | needs a macOS runner or the Apple SDK | ok from Linux, 9 s, Mach-O with an ad-hoc linker signature | Go |
| All three triples in one job | not possible without a macOS runner | 31 s of build, 42 s wall with the image start | Go |
| Stripped size | 4.14 MB | 7.73 / 7.41 / 7.43 MB | Rust |
| Contributor ergonomics | stronger types; slow compile | small language, `gofmt`, fast compile | Go (judgement, not measured) |

## Decision

- `himmel-core` is written in Go: the operator ruled it on 2026-12-19 (OD-W1-1). The module lives at `core/`, requires `go 1.27.5` (a floor in `go.mod`; CI builds with exactly that toolchain and `GOTOOLCHAIN=local`) and pins `mvdan.cc/sh/v3` v3.15.0, and builds static binaries with `CGO_ENABLED=0 -trimpath -ldflags="-s -w"`.
- Rust's wins, about 1-2 ms of start time at p95 and 3.3 MB of binary, do not move the outcome: the all-native event stays near 3-5 ms p95, and the telemetry insert is the same SQLite work in either language.
- Go removes two lasting costs: a second shell model kept in parity with shfmt (a native guard that segments differently from the bash guard is a hole), and a per-target C toolchain matrix plus a macOS runner for every release.
- The darwin-arm64 binary is signed ad-hoc in CI with `rcodesign` 0.29.0, so one artifact has one sha256, and it is never re-signed on a Mac. `rcodesign verify` rejects ad-hoc signatures (it expects a CMS blob), so CI checks that the code directory names `himmel-core`, is not the Go linker's own signature, and that its embedded page hashes equal the file's own.
- The three platform gates below no longer reopen the language. A failure is fixed in Go (signing, packaging, a driver setting or the dispatcher); only a new ruling revisits the language.

Platform gate results, run before the first release:

| Gate | Fails when | Result |
|---|---|---|
| 1. darwin-arm64 on the Mac mini | the `rcodesign`-signed binary does not run or fails `codesign -v` | pass (2026-12-19, macOS 27.2.1): `valid on disk`, `satisfies its Designated Requirement`, `Identifier=himmel-core`, `flags=0x2(adhoc)`, 662+2 hashes; `version --json` runs, an unknown verb exits 2; a copy with 7 bytes changed fails `codesign -v` |
| 2. `modernc.org/sqlite` under WAL | a row is lost under 8 concurrent no-close writers, or a `mode=ro` reader fails beside them, on Linux or the Mac mini | pass on both. Linux: see the table. Mac mini (load 2.9): 800/800 rows, 0 writer errors, writer 9.76 / 15.48 / 192.25 ms, 126 reads, 0 failures |
| 3. All-native fixture before telemetry (decode, typed load of the 162-guard registry, project resolve, select, shell parse, 282-rule prefilter and regex; no insert), 1,000 cold processes, p95 | above 6 ms on the idle test VM, or above 10 ms on the station at load average 30 or below | station pass (load 15.1-15.2): short 1.92 / 3.35 / 5.05 ms, long 1.84 / 3.26 / 5.02 ms. Idle VM run owed: no `core/v*` tag is pushed until it passes |

## Consequences

- `core/bench` holds the gate 3 fixture. `HIMMEL_CORE_GATE3_RUNS=1000 HIMMEL_CORE_GATE3_P95_MS=6 go test -count=1 ./bench -run Gate3 -v` reruns it on any host.
- `.github/workflows/core.yml` runs on every PR that touches `core/` or the guard registry: vet, gofmt, the race tests, `scripts/himmel/test-core-version.sh`, the three triple builds (refused if any is stamped `vcs.modified=true`), the linux-amd64 and linux-arm64 (qemu-user) binaries run, and the darwin-arm64 ad-hoc signature checked. A `core/v*` tag runs only on a commit already on `main`, and the publish job, the only one with write permissions, attests and publishes per-triple tarballs, `SHA256SUMS` and the binaries' `SHA256SUMS.bin`, never marked as the repository's latest release.
- The binary size cap is set once the Config SDK embeds its schemas and validator, at 1.5x that binary's size.
- The writer p99 on the Mac mini (192 ms against 15 ms at p95) is a tail to watch when the telemetry writer lands; it is not a lost row or a failed read.
