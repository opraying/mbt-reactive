# opraying/reactive

Fine-grained push-pull reactivity and demand-driven incremental computation for MoonBit (`native` and `js`, zero FFI, zero external dependencies).

## Packages

| Package | Role |
| --- | --- |
| `opraying/reactive/Reactive` | Typed reactive graph (`Graph`, `Signal`, `Memo`, `LazyMemo`, `Owner`, `ContextKey`, `batch`, `on_cleanup`, `reconcile_keyed`) |
| `opraying/reactive/ReactiveIncr` | Demand-driven Adapton-style incremental collections (`Scope`, `Art`, `MemoTable`, `IncrList`, `IncrTree`) |
| `opraying/reactive/ReactiveTopology` | Value-free arena, dependency tracking, and topological scheduler |

## Usage

Add `"opraying/reactive"` to your `moon.mod` and import `opraying/reactive/Reactive` (or `ReactiveIncr` / `ReactiveTopology`) in `moon.pkg`:

```moonbit
fn main {
  let g = @Reactive.Graph::new()
  let count = g.signal(2)
  let doubled = g.memo(() => count.get() * 2)
  println(doubled.get().to_string())
}
```

## Design

Writes mark dependent nodes dirty; reads pull values on demand, so unobserved memos do not run. An `Owner` scopes effects and `on_cleanup` callbacks and disposes them cleanly when a scope is torn down. `ReactiveIncr` computes tree and list folds incrementally, recomputing only nodes that the forced output depends on.

## Changelog & License

See [`CHANGELOG.md`](CHANGELOG.md) for release notes. Licensed under Apache-2.0 (see [`LICENSE`](LICENSE)).
