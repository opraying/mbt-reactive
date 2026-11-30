# reactive (`mbt-reactive`)

Pure-MoonBit fine-grained push-pull reactivity & incremental computation engine (`opraying/reactive`, `0.1.0`): zero-FFI `native+js` packages (`ReactiveTopology`, `Reactive`, `ReactiveIncr`).

## Layout

| Path | Role |
| --- | --- |
| `ReactiveTopology/` | Value-free arena & Solid 1.9 topological scheduler (`supported_targets = "native+js"`, zero FFI). |
| `Reactive/` | Typed reactive facade (`Graph`, `Owner`, `Signal`, `Memo`, `LazyMemo`, `ReadSignal`, `ContextKey`, `PathStore`, `reconcile_keyed`). |
| `ReactiveIncr/` | Owner-scoped Adapton-style incremental collections & memo tables (`Scope`, `Art`, `MemoTable`, `CellTable`, `IncrList`, `IncrTree`). |
| `examples/` | Runnable sample applications (`examples/hello`). |
| `scripts/` | `reactive-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh`, `check-mbt-idioms.mjs`. |

## Invariants

- **Strict target isolation**: Every package declares `supported_targets = "native+js"` with zero `extern` FFI declarations and zero external module dependencies, compiling and passing tests cleanly on both `--target native` and `--target js`.
- **Consumer neutrality**: Zero consumer-specific internal names or machine-local paths in source files or docs.
- **No generated TypeScript or JavaScript in git**: `check-tree.sh` rejects any `.ts`/`.js`/`.mts`/`.cjs` files.
- **Single-process checking**: `./scripts/reactive-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `js`), never per-package loops.
- **No machine-local paths**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/reactive-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/reactive-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `js`) | `./scripts/reactive-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/reactive-build.sh test` / `test --release` | skipping either target |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/reactive-build.sh fmt-check`, `./scripts/reactive-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/reactive-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/reactive-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/reactive-build.sh generate <Pkg>` | ad-hoc scripts |

## Emitter and Performance Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.
