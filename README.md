# `opraying/reactive` (`mbt-reactive`)

Zero-FFI, dual-target (`native + js`) fine-grained push-pull reactivity and incremental computation engine for MoonBit (`v0.10.22+`).

## Packages

| Package | Role |
| :--- | :--- |
| `ReactiveTopology` | Low-level value-free arena & Solid 1.9 push-pull topological scheduler (`Topology`, `Kind`, `Outcome`, `Frame`, `Stats`, `NodeInfo`). Designed for both typed MoonBit facades and cross-VM/FFI topology hosts. |
| `Reactive` | Ergonomic typed reactive core: `Graph`, `Owner` (`dispose` / `park` / `unpark`), `Signal[T]`, `Memo[T]`, `LazyMemo[T]` (with cycle cutting), `ReadSignal[T]`, zero-node projection `select`, `ContextKey[T]`, `PathStore`, headless keyed LIS reconciler (`reconcile_keyed`), and default-graph convenience helpers. |
| `ReactiveIncr` | Owner-scoped Adapton-style demand-driven incremental engine (`Scope`, `Art[T]`, `MemoTable[A, T]`, `CellTable[T]`, `IncrList[T]`, `IncrTree[T]`, `monoid_of_tree`, `mergesort_list_of_tree`, `tree_of_list`) sharing the same reactive graph. |

## Quick Start

```moonbit
let g = @Reactive.Graph::new()
let count = g.signal(1)
let doubled = g.memo(fn() { count.get() * 2 })
let (owner, _) = g.root(fn() {
  ignore(g.render_effect(fn() { println(doubled.get()) }))
})
ignore(count.set(2))
owner.dispose()
```

## Build & Verify

See [`BUILD.md`](BUILD.md) and [`AGENTS.md`](AGENTS.md).
