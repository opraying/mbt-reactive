# opraying/reactive — Consumer Guide

Pure-MoonBit fine-grained push-pull reactivity & incremental computation (`native+js`, zero FFI, zero external dependencies).

## Packages

- `opraying/reactive/Reactive`: `Graph`, `Signal`, `ReadSignal`, `Memo`, `LazyMemo`, `Owner`, `ContextKey`, `batch`, `untrack`, `on_cleanup`, `reconcile_keyed`.
- `opraying/reactive/ReactiveIncr`: `Scope`, `Art`, `MemoTable`, `IncrList`, `IncrTree` (demand-driven incremental computation).
- `opraying/reactive/ReactiveTopology`: low-level value-free arena and topological scheduler.

## Core Rules for Consumers

- **Graph & Owner scoping**: Create signals, memos, and effects inside an explicit `Graph` (e.g., `Graph::new()` + `g.root(...)` or `g.with_owner(...)`). Dispose the returned `Owner` (`g.dispose_owner(owner)`) when tearing down a view/subtree so effects and `on_cleanup` callbacks do not leak.
- **Push-pull laziness**: Unread `LazyMemo`s and unobserved `Memo`s do not recompute on writes; call `.get()` inside a reactive tracking scope or `.peek()` when you intentionally want a non-tracking read.
- **Batching & untracked reads**: Group multi-signal state updates with `g.batch(...)` to avoid intermediate effect runs. Use `g.untrack(...)` when reading reactive values inside setup code or callbacks that must not subscribe.
- **Keep reactive graphs isolated**: Do not mix nodes created by different `Graph` instances, and inspect `pkg.generated.mbti` in `.mooncakes/opraying/reactive/` for exact signatures.
