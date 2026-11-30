# Changelog

## 0.1.0 (2026-11-30)

- Initial release of standalone pure-MoonBit (`native + js`, zero-FFI) reactivity and incremental computation module `opraying/reactive`.
- `ReactiveTopology`: Value-free slot arena with generation counters, Solid 1.9 two-phase (`Effect` / `UserEffect`) glitch-free push-pull topological scheduler, zero-node edge projection pruning, owner parking/unparking with park guards, context frames, schedule hook, failure capture, runaway guard, and 64-bit telemetry (`Stats`, `NodeInfo`).
- `Reactive`: Typed `Graph`, `Owner`, `Signal[T]` (unowned-safe `Signal::new` + imperative `subscribe`), `Memo[T]`, `LazyMemo[T]` (with cycle cutting), `ReadSignal[T]`, `ContextKey[T]`, `PathStore` (`ArrayView` path APIs), headless keyed LIS reconciler (`longest_increasing_subsequence`, `Graph::reconcile_keyed`), and default-graph helpers.
- `ReactiveIncr`: Owner-scoped Adapton-style demand-driven incremental engine (`Name`, `Scope`, `Art[T]`, `MemoTable[A, T]`, `CellTable[T]`, `IncrList[T]`, `IncrTree[T]`, `monoid_of_tree`, `mergesort_list_of_tree`, `tree_of_list`).
