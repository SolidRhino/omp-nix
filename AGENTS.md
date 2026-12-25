# Repository Guidelines

## Project Overview

`omp-nix` packages **oh-my-pi** (`omp`) — a coding agent shipped by
[can1357/oh-my-pi](https://github.com/can1357/oh-my-pi) as prebuilt Bun single-file executables.
There is **no application source here**: the repo downloads release binaries, hashes them, and
exposes them as a Nix flake (package + overlay). CI tracks upstream releases and rewrites
`versions.json`.

Published flake ref: `github:SolidRhino/omp-nix`. `upstream` points at `yuxqiu/omp-nix`; both are
forks of the same layout, so upstream's README/URLs are not authoritative for this repo.

## Architecture & Data Flow

```
can1357/oh-my-pi GitHub release (4 assets)
        │  scripts/update.sh  (GitHub SHA-256 digest, fallback prefetch)
        ▼
   versions.json  ──builtins.fromJSON──►  flake.nix
                                              │ platformMap: nix system → {url,hash}
                                              ▼
                                        package.nix  (callPackage)
                                          ├─ omp-bin: fetchurl → $out/bin/omp (dontFixup)
                                          └─ outer:  patchelf (Linux) | makeWrapper (Darwin)
        .github/workflows/update.yml: script → build → version+smoke test → commit → release
```

Two invariants drive every change:

1. **`versions.json` is the only version source.** `flake.nix` reads it at evaluation time; nothing
   else hardcodes a version. Bumping the package = regenerating that file.
2. **The binary is a Bun single-file executable.** Its JS bundle is a `.bun` PROGBITS section the
   runtime finds by reading its own image. Any fixup that rewrites/shrinks it (strip, RPATH
   shrinking) degrades the app to a bare Bun runtime: `omp --version` prints `1.3.x` and subcommands
   vanish. Hence `dontStrip = true` and `dontPatchELF = true` in `package.nix`. `patchelf
   --set-interpreter` is safe because it only shifts bytes.

Per platform: Linux needs the interpreter patched to the Nix store; Darwin gets a `makeWrapper`
script (the Mach-O binary is left byte-identical). Unsupported systems throw from `platformMap`.

## Key Directories

Repo root is flat; `modules/` holds the two option modules. `tests/` covers release update and runner-capacity recovery.

| Path | Purpose |
|------|---------|
| `flake.nix` | Modern `nixpkgs` (unstable), separate `nixpkgs-intel` compatibility pin. `supportedSystems` (4), `forAllSystems = genAttrs`, `platformMap`, `packages.<system>.{default,oh-my-pi}`, `overlays.default` → `pkgs.oh-my-pi`, `homeManagerModules.default`/`.omp`, `nixosModules.default`/`.omp`, `checks.<system>.module-evaluates` |
| `modules/home-manager.nix` | `programs.omp.{enable,package,settings}`; writes `~/.omp/agent/config.yml` as a writable copy via `home.activation` (a store symlink breaks omp's flock/rewrite) |
| `modules/nixos.nix` | `programs.omp.{enable,package}` → `environment.systemPackages`. No `settings`: config is per user |
| `package.nix` | `callPackage` args `version`/`url`/`nixHash`; two-stage derivation; Bun-preservation flags; per-OS install phase; `meta` (MIT, `mainProgram = "omp"`) |
| `versions.json` | `ompVersions.version` + `urls.<os>.<arch>.{url,hash}`. The only file automation mutates |
| `scripts/update.sh` | Polls the latest upstream release, maps assets, computes SRI hashes, rewrites `versions.json` |
| `.github/workflows/update.yml` | Scheduled + manual update pipeline |
| `flake.lock` | Pins modern unstable and the original Intel Darwin compatibility revision `d2339023` (2026-05-15). CI never updates either |

Absent: `LICENSE`, `apps`, `devShells`, `formatter`, lint/format config.

## Development Commands

```bash
nix build .#oh-my-pi                     # current system
nix build .#oh-my-pi --system x86_64-darwin   # cross-check another arch (works on Apple Silicon)
nix run .#oh-my-pi -- --version          # must print e.g. omp/19.8.2, NOT 1.3.x
nix flake check --all-systems --no-build # evaluate every declared system
nix flake check                         # build the native module checks
python3 -B -m unittest discover -s tests -p 'test_*.py'
./scripts/update.sh                      # regenerate versions.json from the latest release
```

`nix flake check` evaluates (and, without `--no-build`, builds) `checks.<system>.module-evaluates`
per system; it also builds `checks.<system>.module-config`, which exercises the rendered YAML in an
isolated HOME. Use `--all-systems --no-build` for cross-platform evaluation. The evaluation check
stubs `home.packages` / `home.activation` / `environment.systemPackages` and runs bare `lib.evalModules`,
so it proves both modules evaluate without Home Manager or NixOS in scope.

## Code Conventions & Common Patterns

- **Nix:** 2-space indent, `let ... in`, `lib.optional` for conditional deps, plain
  `callPackage`-style argument sets (no `overrideAttrs` chains). Follow the surrounding style.
- **Shell:** Bash compatible with the macOS system shell (indexed arrays), `set -euo pipefail`, and
  `cd "$(dirname "${BASH_SOURCE[0]}")/.."` so the script always runs from the repo root.
  Dependencies: `curl`, `jq`, `nix` (`nix-prefetch-url`, `nix hash convert`). The release lookup
  is unauthenticated locally (60 requests/hour per IP) and uses `GITHUB_TOKEN` when CI exports it —
  shared runner IPs otherwise hit that cap and fail with `curl: (22) 403`.
- **Hashes are SRI** (`sha256-...=`): validated GitHub asset digests are converted using
  `nix hash convert --hash-algo sha256 --to sri`; only a missing digest falls back to
  `nix-prefetch-url --type sha256`. `fetchurl` verifies downloaded bytes at build time.
- **Version comparison is exact string equality** on the tag with a leading `v` stripped — no
  semver logic, no range checks.
- **Error handling in the update path:** missing upstream assets exit **3** ("not published yet",
  CI treats it as retry); every other non-zero exit is a real failure and goes red.
- **No partial updates:** all four assets are resolved and hashed before `versions.json` is written,
  so a missing asset exits (code 3) with the manifest untouched. The write goes to a
  `mktemp ./versions.json.tmp.XXXXXX` file in the same directory and is `chmod 644`'d then `mv`'d
  into place, so an interrupted or failing `jq` cannot truncate the real manifest and a stale
  file/symlink at the temp name cannot be reopened; the `trap ... EXIT` removes it.
- **`platformMap` is the contract:** `x86_64-linux | aarch64-linux | x86_64-darwin |
  aarch64-darwin` → `urls.{linux,darwin}.{x86_64,aarch64}`.

### Adding a platform or renaming an asset

Five places must stay in lockstep or evaluation/build breaks:

1. the indexed platform/architecture arrays in `scripts/update.sh`
2. The manifest projection in that updater
3. `versions.json` schema
4. `supportedSystems` + `platformMap` in `flake.nix`
5. The platform table in `README.md`

## Important Files

- `flake.nix` — entry point; evaluation-time contract with `versions.json`.
- `package.nix` — the only build logic. Keep the comments above `dontStrip`/`dontPatchELF` accurate;
  they explain the primary regression mode.
- `scripts/update.sh` — the whole update algorithm; exit code 3 has a matching handler in
  `.github/workflows/update.yml`.
- `.github/workflows/update.yml` — the release pipeline, four jobs: `update` (schedule/dispatch:
  runs the script, uploads `versions.json` as an artifact), `build-check` (the two Linux systems
  against that artifact), `publish` (push + release, only if both Linux systems passed), and
  `reconcile-release` (`if: always()`, recreates a missing release from `origin/main`). Only
  `refs/heads/main` may run the write jobs. `publish` checks out `github.sha` and pushes with
  `git push origin HEAD:main` — **never** `git pull --rebase`, so if main moved during the matrix
  the push fails instead of publishing a tree nobody built. Cron `17 */2 * * *`; triggers are
  `schedule` + `workflow_dispatch` only.
- `.github/workflows/darwin-check.yml` — the non-blocking Darwin signal, on the same
  `workflow_run: [CI] completed` trigger as `ci-followup.yml`, in its own concurrency group
  (`darwin-check-<run id>`). Its `check` legs are cancelled by macOS capacity shortfalls, which
  would make any run that contains them conclude `failure`; that is why they are not jobs in
  `ci-followup`. Reads the `published-sha` artifact so it builds the published commit.
- `.github/workflows/verify.yml` — push/PR builds, in a **separate workflow with its own
  concurrency group** (`verify-<ref>`, not `ci-<ref>`). Load-bearing: when both shared `ci-<ref>`
  with `cancel-in-progress: false`, a verify run held the main slot for as long as its slowest leg
  waited. Observed on run 51416307253: queued on `verify x86_64-darwin` from 19:14, still
  unresolved after >20 min on attempt 2, which by construction blocks any schedule run created in
  that window. A canary must never be able to delay a release. `ci-followup` keys on
  `ci-followup-<run id>`, so it never collides either.
- Third-party actions are pinned to full commit SHAs with a `# vX.Y.Z` comment
  (`cachix/install-nix-action`, `dependabot/fetch-metadata`); the first-party
  `actions/*` stay on moving major tags. Dependabot rewrites the SHA and comment
  together, so never edit a pin by hand without the matching SHA — resolve it with
  `git ls-remote <repo> 'refs/tags/vX.Y.Z^{}' 'refs/tags/vX.Y.Z'` and take the `^{}`
  line when present (annotated tag: that is the commit, the other is the tag object).
- `versions.json`, `flake.lock` — generated/pinned state; edit only via the script or `nix flake
  update`.

## Runtime/Tooling Preferences

- **Nix is the sole build system** (flakes enabled). There is no formatter, devshell, linter, or
  pre-commit config — do not add one incidentally.
- `nixpkgs` tracks modern `nixos-unstable`; `nixpkgs-intel` deliberately pins the
  former revision for Intel Darwin. Only `versions.json` is committed by release CI.
- `build-check` builds and runs the native module checks on `ubuntu-latest` (x86_64-linux) and
  `ubuntu-24.04-arm` (aarch64-linux) before any automation push. The two Darwin systems are not part
  of the release gate; they are built after a release by `darwin-check.yml`. `verify.yml` covers
  all four platforms as an independent signal. Pushes made by `GITHUB_TOKEN` do
  not trigger workflows, which is why the update flow runs its matrix as `build-check` inside the
  same run. Local builds remain the fastest way to check a platform before pushing.
- Automation commit format (opencommit style, emoji first): subject
  `⬆️ chore(deps): update oh-my-pi to <version>`, body `Upstream changelog: <url>`.
  Upstream has no `CHANGELOG.md`; the release notes are the changelog.
  The URL is passed through from the release API's `html_url` (written by
  `scripts/update.sh` to `$GITHUB_OUTPUT` as `release_url`), never rebuilt from
  the version, because upstream tags appear both as `v19.8.2` and `19.8.2`.

## Testing & QA

Unit tests cover the stable-release/digest update and runner-capacity recovery policies. Native CI
executes module checks and, after `nix build`, the following runtime assertions:

1. `./result/bin/omp --version` must report exactly the version from `versions.json` — the check
   strips everything before the last `/` and compares for equality, so `19.8.20` cannot satisfy
   `19.8.2`. A Bun version here means the `.bun` section was stripped, which catches
   `dontStrip`/`dontPatchELF` regressions.
2. `./result/bin/omp --smoke-test` must exit 0 (upstream-provided flag; semantics live in the
   binary, not in this repo).

Manual equivalent:

```bash
nix build .#oh-my-pi --print-build-logs
./result/bin/omp --version && ./result/bin/omp --smoke-test
```

### Runner-capacity failures

A hosted runner that is never acquired reports `cancelled` with **zero steps** and `runner_id: 0`.
Both macOS labels do this in turn — on 2026-12-23 the `macos-15-intel` pool was healthy for four
consecutive runs while `macos-latest` was not, then the two swapped — so removing one leg would not
unblock anything. It cost upstream versions 19.8.7, 19.8.8 and 19.8.11 outright, and GitHub's own
job annotation confirms the cause: `The job was not acquired by Runner of type hosted even after
multiple attempts`, after 901 s with zero steps.

Two deliberate consequences:

1. **macOS is not a release gate.** `build-check` covers the two Linux systems, so a macOS capacity
   shortfall cannot block `publish`. `darwin-check.yml` still builds and smoke-tests both Darwin
   systems, as a signal; nothing waits on it. The gate is therefore "every system that can be
   scheduled on Linux"; the Darwin wrapper is verified after the fact.

   It is its **own workflow**, not a job in `ci-followup.yml`. Run 51424004316 showed why: the
   `inspect` job classified the CI run at 19:53:27 while the Darwin legs only started at 19:53:30,
   so the classifier saw them as `queued`; 15 minutes later they were cancelled for lack of a
   runner and that run ended `failure`. Putting the signal inside the retry workflow meant every
   release produced a red `CI follow-up` run for a reason unrelated to retrying.

   The handoff is an artifact, not a guess about main. `publish` writes the SHA it pushed to
   `published-sha/sha` and uploads it *before* creating the release, so a run that pushes and then
   dies still hands it over. `darwin-check.yml` downloads that artifact by `run-id` and checks out
   `published_sha` in both Darwin legs. Never derive it from main's tip: main can advance between
   the push and the follow-up run (a human push, the next schedule), which makes any `HEAD~1` test
   wrong and would build an unpinned commit. The SHA is validated as 40 hex chars and confirmed to
   exist via the commits API before it is used.
2. **The retry is a separate workflow.** A running workflow cannot re-run its own jobs: the API
   answers `403 This workflow is already running`. `.github/workflows/ci-followup.yml` triggers on
   `workflow_run: [CI, Darwin check] completed` and classifies the run's jobs from the API: any `failure`, or any
   `cancelled` job that had a runner or ran a step, is a real break and vetoes the retry; only
   `cancelled` + `runner_id == 0` + zero steps counts as a shortfall. It then calls
   `POST runs/{id}/rerun-failed-jobs`, which re-queues the cancelled legs and runs their dependents
   (`publish`) while carrying the successful ones over — so the four asset downloads and SRI hashes
   are not repeated. Attempts are capped at 3 (`github.event.workflow_run.run_attempt`), and
   `workflow_run` only fires for a workflow file that exists on the default branch — so the retry
   only takes effect from the first `CI` run after this file is merged.

   A manual cancel has the **same** job shape as a capacity shortfall (`cancelled`,
   `runner_id: 0`, zero steps). Run 51416307253 showed the failure mode: cancelling it by hand made
   `ci-followup` restart it, fighting the operator. The only discriminator GitHub exposes is the
   check-run annotation — `The job was not acquired by Runner of type hosted...` for capacity,
   `The run was canceled by @user.` for a person. The classifier therefore retries only on
   **positive** evidence: every shortfall-shaped job must carry the capacity annotation. A manual
   cancel, an empty annotation list, or a failed annotation read all skip the retry. Never invert
   this to "retry unless it says cancelled by a user": absence of an annotation is not capacity.

   A capacity retry re-executes `publish`, so its release-side steps must be repeatable: the
   artifact upload passes `overwrite: true` and `gh release create` is skipped when the release
   exists. The commit step deliberately has **no** "versions.json on main already carries VERSION,
   so reuse main's SHA" shortcut — that would attach the release and the Darwin check to a tree the
   Linux gate never built in this run. A rejected push is the correct outcome there;
   `reconcile-release` creates the missing release from `origin/main`. The retry budget is four
   attempts total (attempts 1-3 may re-run, `run_attempt > 3` defers to the next schedule), the
   same as the removed `retry-capacity` job's retry 0..3.

Never gate on `needs.build-check.result`: when a matrix leg is cancelled before a runner is
acquired, GitHub still reports the aggregate result as `success` (community discussion #211624)
while `publish` is skipped by the real conclusion. Never move the retry back inside `update.yml` —
`actionlint` and the YAML both accept the version that can only ever 403.

The Darwin inspect job records `darwin-target-<sha>` before its matrix queues. A later successful
no-op release poll resolves the latest published wrapper tag and validates the version manifest at
that exact commit. It uses the recorded run and shared classifier to recover capacity-only cases
(after the bounded retry series or a stale follow-up), never manual cancellations or real failures.
The marker also avoids duplicate checks while a run is in progress or after success. Both workflows
read check-run annotations with `checks: read`; only the separate retry job has `actions: write`.

Gaps to keep in mind: a capacity shortfall can still turn a human push red, but verify never delays
a scheduled release. The Apple Silicon verify canary is not an additional Dependabot merge gate.
The OMP runtime assertions are version plus `--smoke-test`; deeper subcommand behavior can regress
green. After changing the updater, run the unit tests and confirm Nix builds the pinned binaries.
