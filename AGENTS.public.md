# opraying/reactive — Consumer Guide

Zero-FFI pure-MoonBit fine-grained push-pull reactivity and demand-driven incremental computation (`native+js`, stdlib-only).

## Architecture

Three layered packages: `ReactiveKernel` holds pure integer state-transition and rank-lattice functions; `ReactiveTopology` implements the value-free node arena, dependency edges, owner tree, and topological scheduler; `Reactive` wraps the topology in typed `Graph`, `Signal`, `Memo`, `LazyMemo`, `Owner`, `Context`/`ContextKey`, `PathStore`, `SelectorIndex`, `CausalRing`, and `reconcile_keyed`; `ReactiveIncr` adds Adapton-style `Scope`, `Art`, `MemoTable`, `IncrList`, `IncrTree`, and `ProjectedList` for incremental collections.

## Packages

- `opraying/reactive/Reactive`: `Graph`, `Signal`, `ReadSignal`, `Memo`, `LazyMemo`, `Owner`, `Context`, `ContextKey`, `PathStore`, `SelectorIndex`, `Redacted`, `CausalRing`, `batch`, `untrack`, `on_cleanup`, `reconcile_keyed`.
- `opraying/reactive/ReactiveIncr`: `Scope`, `Art`, `CellTable`, `MemoTable`, `IncrList`, `IncrTree`, `ProjectedList`, `tree_fold_up`, `monoid_of_tree`, `list_map_lazy`, `list_filter_lazy`.
- `opraying/reactive/ReactiveTopology`: low-level value-free `Topology` arena, `Stats`, `NodeInfo`, and topological scheduler.
- `opraying/reactive/ReactiveKernel`: pure state/rank transition constants and helpers.

## Common Usage Patterns

```moonbit
let g = @Reactive.Graph::new()
let (owner, (count, doubled)) = g.root(() => {
  let count = g.signal(2)
  let doubled = g.memo(() => count.get() * 2)
  ignore(g.render_effect(() => println(doubled.get().to_string())))
  (count, doubled)
})
g.batch(() => {
  ignore(count.set(3))
  ignore(count.update(n => n + 1))
})
owner.dispose()
```

```moonbit
// Demand-driven incremental fold with ReactiveIncr
let scope = @ReactiveIncr.Scope::new(g)
let tree = @ReactiveIncr.IncrTree::from_array([1, 2, 3, 4])
let sum_tbl = @ReactiveIncr.monoid_of_tree(scope, 0, x => x, (a, b) => a + b)
let total = sum_tbl.named(@ReactiveIncr.name_of_string("sum"), tree).force()
scope.dispose()
```

## Consumer Invariants & Pitfalls

- **Scope effects and cleanups under an `Owner`**: Allocate effects and `on_cleanup` hooks inside `g.root(...)` or `g.with_owner(...)`, and call `owner.dispose()` (or `g.dispose_owner(owner)`) on teardown so subscriptions do not leak. `Signal::new` allocates unowned so standalone signals can outlive a transient owner.
- **Push-pull laziness and tracking**: Unobserved `Memo`s and unread `LazyMemo`s do not recompute on writes. Call `.get()` inside reactive scopes to subscribe, or `.peek()` when you intentionally want an untracked read.
- **Batching and `untrack`**: Wrap multi-signal updates in `g.batch(...)` to run effects once per wave, and wrap setup reads or event handlers in `g.untrack(...)` so they do not accidentally subscribe to the enclosing computation.
- **Isolate graphs and dispose incremental scopes**: Never mix nodes created on different `Graph` instances, and call `scope.dispose()` when tearing down `ReactiveIncr` `Scope`s.
