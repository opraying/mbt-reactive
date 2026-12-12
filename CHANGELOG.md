# Changelog

## [0.1.8] - 2026-12-12

_Changes since `6d8b72ccd0d96dc55d3775f1645570a3193f527a`_

### Bug Fixes

- fix(package): ship only packages and standard docs (#2) (`77180aa`)

## [0.1.7] - 2026-12-12

_Changes since `4f7d6b1c3e96ef69410aba3b14d8eac4fa82bc00`_

### Features

- feat(verify): add ReactiveKernel proof ring-0 and fix runaway-stranded STALE recovery (`4e88ecf`)
- feat(reactive): add Redacted[T], ct_eq_bytes/ct_eq_str, and bump v0.1.6 (`bcc09de`)
- feat(reactive): add tree-scoped Context[T], CausalRing, and strict read guard (`421d21f`)
- feat(reactive): add O(1) SelectorIndex and incremental ProjectedList filter/sort_by (v0.1.3) (`baa557b`)

### Bug Fixes

- fix(topology): track memo Failed separately from CLEAN (`326dff5`)
- fix(reactive): clear queues in place on runaway and recurse PathNode::prune_children into len (v0.1.2) (`3ad250c`)

### Other Changes

- chore(reactive): bump v0.1.5 and add 500-node Context[T] dogfooding benchmark (`174c1fb`)
- test(reactive): add 5k-fanout and 10k-update extreme stress test (`638dbe4`)
- build(bench): declare the bench as pkgtype(kind: "executable") (`dbaa583`)
- ci: check version() against moon.mod (`78c4cf8`)
- build: check-fmt.sh covers moon.pkg/moon.mod (objc2 version) (`0bccc2c`)
- release: 0.1.1 (fix MemoTable eviction, projection/owner leaks, unwind hygiene, hot-path allocs) (`ae45c1c`)
- docs: unify AGENTS.md to standard mbt-* template (`87835dc`)
- docs: rewrite the README around scripts, design, and an example (`227aef6`)
- chore(infra): add Nix flake.nix, flake.lock, and .envrc pinning MoonBit v0.10.22 (`85b535a`)

## 0.1.7 (2026-12-11)

- Fix (`ReactiveKernel` Ring-0 formal proofs via `moon prove`): fix runaway-stranded `STALE` recovery in reactive graph propagation.

## 0.1.6 (2026-12-11)

- **Reactive**: Added zero-dependency value-level secret redaction (`Redacted[T]`, `Redacted::new`, `Redacted::expose`, `Redacted::expose_map`, `Redacted::is_empty`, `Redacted::to_json_string`, `Show`/`Debug` always rendering `"[redacted]"`, `Eq`) and constant-time comparisons (`ct_eq_bytes`, `ct_eq_str`).

## 0.1.5 (2026-12-11)

- **Reactive**: Added tree-scoped typed reactive `Context[T]` (`Context::new(default_fn, same?)`, `Computed[T]`) with owner-scoped provider memos, zero global revision signal, custom `same` pruning, and automatic `Owner::dispose()` slot cleanup.
- **Reactive**: Added zero-overhead-when-disabled `CauseId` + `CausalRing` (`FactKind`, `ConsequenceKind`, cross-frame root linking) and optional strict untracked-read diagnostic guard (`with_strict_read_guard` / `untracked_batch`).
- **Reactive**: Added 500-node Studio/Dashboard dogfooding benchmark (`Reactive/context_dogfood_test.mbt`) comparing tree-scoped `Context[T]` vs naive global theme signal; aligned `version()` with `moon.mod` (`0.1.5`).

## 0.1.2 (2026-12-03)

- **ReactiveTopology**: Cleared `self.updates` and `self.effects` in place inside `Topology::count_run` instead of replacing `self.updates` and nulling `self.effects`, preventing nested `run_updates` outer queue clobbering and `queue_pool` leaks on runaway abort.
- **Reactive**: Added missing `pruned += c.prune_children()` recursion for `self.len` inside `PathNode::prune_children` so unwatched descendants under `Len` nodes are pruned cleanly.

## 0.1.1 (2026-12-03)

- **ReactiveIncr**: Fixed nominal `MemoTable::named` eviction in `sweep_unobserved` (`root_named` and `ns_named` now expect `observer_count(arg_sig) == 1` for the memo's own plain observer slot), allocated child `Scope.owner` as parent-owned (`owned_by_parent`) to avoid accumulating `parent.cleanups`, and added `defer` restoration in `Scope::with_path`.
- **ReactiveTopology**: Cleared `src_proj`/`obs_proj` tail slots to `None` before `unsafe_pop()` and nulled `s.obs_proj` when empty; reused `Node.src_seen` via `.clear()` across reruns; guarded owner attachment/context frames with `is_live_owner` (and normalized disposed owners in `with_owner`); added `Topology::set_on_release`; added runaway `break` in `run_render_effects` and `defer` unwind restoration for `ancestors_buf`, `updates`, and `run_computation` state.
- **Reactive**: Cleared `Signal.listeners` on owned signal release (`on_release`) and switched `Signal::subscribe` unsubscribe to in-place `Array::retain`; allocated `reconcile_keyed` `driver_owner` as parent-owned and removed duplicate `old_map` allocation; skipped deep equality on unobserved intermediate `PathNode`s in `PathStore::commit`; inlined `Signal::get` and eliminated `() => project(...)` closure allocations in `select_with`.
- **Tooling**: Excluded `bench` in `scripts/api-snapshot.sh` and `scripts/test-sdk-consumer.sh`, and added `--git-common-dir` worktree and prior-semver baseline fallbacks to `scripts/ci.sh`.

## 0.1.0 (2026-11-30)

- Initial release of standalone pure-MoonBit (`native + js`, zero-FFI) reactivity and incremental computation module `opraying/reactive`.
- `ReactiveTopology`: Value-free slot arena with generation counters, Solid 1.9 two-phase (`Effect` / `UserEffect`) glitch-free push-pull topological scheduler, zero-node edge projection pruning, owner parking/unparking with park guards, context frames, schedule hook, failure capture, runaway guard, and 64-bit telemetry (`Stats`, `NodeInfo`).
- `Reactive`: Typed `Graph`, `Owner`, `Signal[T]` (unowned-safe `Signal::new` + imperative `subscribe`), `Memo[T]`, `LazyMemo[T]` (with cycle cutting), `ReadSignal[T]`, `ContextKey[T]`, `PathStore` (`ArrayView` path APIs), headless keyed LIS reconciler (`longest_increasing_subsequence`, `Graph::reconcile_keyed`), and default-graph helpers.
- `ReactiveIncr`: Owner-scoped Adapton-style demand-driven incremental engine (`Name`, `Scope`, `Art[T]`, `MemoTable[A, T]`, `CellTable[T]`, `IncrList[T]`, `IncrTree[T]`, `monoid_of_tree`, `mergesort_list_of_tree`, `tree_of_list`).


