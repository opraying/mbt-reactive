///|
fn main {
  let g = @Reactive.Graph::new()
  let count = g.signal(2)
  let doubled = g.memo(() => count.get() * 2)
  let lazy_triple = g.lazy_memo(() => count.get() * 3)
  let scope = @ReactiveIncr.Scope::new(g)
  let tree = @ReactiveIncr.IncrTree::from_array([1, 2, 3, 4])
  let sum_tbl = @ReactiveIncr.monoid_of_tree(scope, 0, x => x, (a, b) => a + b)
  let total = sum_tbl.named(@ReactiveIncr.name_of_string("sum"), tree).force()
  println(
    "opraying/reactive " +
    @Reactive.version() +
    ": doubled=" +
    doubled.get().to_string() +
    " lazy=" +
    lazy_triple.get().to_string() +
    " sum=" +
    total.to_string(),
  )
  scope.dispose()
}
