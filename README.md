# opraying/reactive

Fine-grained reactivity for MoonBit, on `native` and `js`, with no FFI. A graph holds signals, memos, and owners. An incremental layer computes over the same graph and throws away work the reader did not ask for.

`opraying/ui`, `opraying/effect-ui`, and `opraying/reconciler` sit on this graph. They do not grow a second reactive runtime.

## Scripts

`./scripts/reactive-build.sh` is the entry point: `check` and `test`. `./scripts/ci.sh` is the full gate. `./scripts/new-app.sh` scaffolds an example. Commands and invariants are in `AGENTS.md`.

## Design

Writes mark nodes dirty. Reads pull values, so a memo that nobody reads does not run. An owner disposes, parks, or unparks the effects created under it. The incremental layer is demand-driven: a tree fold recomputes the nodes the forced result depends on.

## Example

`examples/hello` builds a signal, a memo, and a folded tree:

```moonbit
fn main {
  let g = @Reactive.Graph::new()
  let count = g.signal(2)
  let doubled = g.memo(() => count.get() * 2)
  println(doubled.get().to_string())
}
```

Run it with `moon run examples/hello` on `native` or `js`.

## Packages

`ReactiveTopology` is the value-free arena and the scheduler. `Reactive` is the typed graph: `Signal`, `Memo`, `Owner`, and `ContextKey`. `ReactiveIncr` is the demand-driven layer: cells, memo tables, and incremental lists and trees.

## License

Apache-2.0. Copyright the opraying contributors.
