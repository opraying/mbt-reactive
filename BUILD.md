# Build, Test & Packaging Guide (`opraying/reactive`)

How to check, test, run examples, and package consumer SDKs for pure-MoonBit `opraying/reactive`.
Invariants live in [`AGENTS.md`](AGENTS.md).

## 1. Prerequisites

- MoonBit toolchain (`moon` / `moonc` v0.10.22+).
- Zero external module dependencies (`supported_targets = "native+js"`).

## 2. Unified CLI and Forced Recipes

| Command | Role |
| --- | --- |
| `./scripts/reactive-build.sh generate [Pkg ...] [--with-deps] [-j N] [--force] [--check]` | Pure-MoonBit generate hook (no-op stamp). |
| `./scripts/reactive-build.sh check [Pkg ...]` | Run ONE `moon check --deny-warn --target native` and ONE `moon check --deny-warn --target js`. |
| `./scripts/reactive-build.sh test [args...]` | Run `moon test` on both `native` and `js`. |
| `./scripts/reactive-build.sh build <path>` / `run <path>` | `moon build` / `moon run` (`MOON_TARGET=native\|js`). |
| `./scripts/reactive-build.sh pack [--generate] [--check]` | Stage consumer tarball `_release/reactive-<version>.tar.gz`. |
| `./scripts/reactive-build.sh publish-check` | Tree invariants, 0-warning dual-target check, and `.moonignore` archive check. |
| `./scripts/reactive-build.sh fmt` / `fmt-check` | Format / check MoonBit sources via `moonfmt`. |

| # | Situation | Command |
| --- | --- | --- |
| **R1** | Stamp one package | `./scripts/reactive-build.sh generate <Pkg> --with-deps` then `check` |
| **R2** | Stamp all packages | `./scripts/reactive-build.sh generate` then `check` |
| **R3** | 0-warning dual-target check | `./scripts/reactive-build.sh check` |
| **R4** | Runtime tests | `./scripts/reactive-build.sh test` or `test --release` |
| **R5** | Tree, fmt, publish check | `./scripts/check-tree.sh` and `./scripts/reactive-build.sh publish-check` |
| **R6** | Full CI gate, once | `./scripts/ci.sh` |
| **R7** | Consumer tarball & workspace smoke | `./scripts/reactive-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` |
| **R14** | Force generate hook | `./scripts/reactive-build.sh generate --force` |
| **R15** | Targeted generate hook | `./scripts/reactive-build.sh generate <Pkg>` |
