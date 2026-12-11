/// - **Overlay**: higher-order — Demand-driven `LazyMemo[T]` with cycle cutting and zero-node projection reads.

///|
/// Demand-driven cached computation: never runs until read, never recomputes
/// while unobserved, supports recursive cycle cutting (`get_cycle`), and disposes
/// automatically with its `Owner`.
pub struct LazyMemo[T] {
  priv graph : Graph
  priv mut id : Int32
  priv mut generation : Int32
  priv mut value : T?
}

///|
/// Create a standalone `LazyMemo[T]` on `Graph::default_graph()` using `Eq`.
pub fn[T : Eq] LazyMemo::new(compute : () -> T) -> LazyMemo[T] {
  Graph::default_graph().lazy_memo(compute)
}

///|
/// Create a standalone `LazyMemo[T]` on `Graph::default_graph()` with custom equality `same`.
pub fn[T] LazyMemo::new_with(
  compute : () -> T,
  same~ : (T, T) -> Bool,
) -> LazyMemo[T] {
  Graph::default_graph().lazy_memo_with(compute, same~)
}

///|
/// Create a demand-driven `LazyMemo[T]` under the current owner using `Eq`.
pub fn[T : Eq] Graph::lazy_memo(self : Graph, compute : () -> T) -> LazyMemo[T] {
  self.lazy_memo_with(compute, same=(a, b) => a == b)
}

///|
/// Create a demand-driven `LazyMemo[T]` under the current owner with custom equality `same`.
pub fn[T] Graph::lazy_memo_with(
  self : Graph,
  compute : () -> T,
  same~ : (T, T) -> Bool,
) -> LazyMemo[T] {
  let cell : LazyMemo[T] = {
    graph: self,
    id: @ReactiveTopology.NONE,
    generation: 0,
    value: None,
  }
  let id = self.topo.lazy_memo_node(() => {
    let next = compute()
    match cell.value {
      Some(prev) if same(prev, next) => @ReactiveTopology.Same
      _ => {
        cell.value = Some(next)
        @ReactiveTopology.Changed
      }
    }
  })
  cell.id = id
  cell.generation = self.topo.generation(id)
  cell
}

///|
/// Create a fallible demand-driven `LazyMemo[T]` whose errors are captured in `Graph::take_failures()`.
pub fn[T : Eq] Graph::try_lazy_memo(
  self : Graph,
  compute : () -> T raise,
) -> LazyMemo[T] {
  self.try_lazy_memo_with(compute, same=(a, b) => a == b)
}

///|
/// Create a fallible demand-driven `LazyMemo[T]` with custom equality `same`.
pub fn[T] Graph::try_lazy_memo_with(
  self : Graph,
  compute : () -> T raise,
  same~ : (T, T) -> Bool,
) -> LazyMemo[T] {
  let cell : LazyMemo[T] = {
    graph: self,
    id: @ReactiveTopology.NONE,
    generation: 0,
    value: None,
  }
  let id = self.topo.lazy_memo_node(() => {
    let next = compute() catch { e => return @ReactiveTopology.Failed(e) }
    match cell.value {
      Some(prev) if same(prev, next) => @ReactiveTopology.Same
      _ => {
        cell.value = Some(next)
        @ReactiveTopology.Changed
      }
    }
  })
  cell.id = id
  cell.generation = self.topo.generation(id)
  cell
}

///|
/// Demand the up-to-date value and track it in the active observer.
/// Aborts on a recursive cycle or if evaluation failed before producing a value.
pub fn[T] LazyMemo::get(self : LazyMemo[T]) -> T {
  self.get_cycle(None)
}

///|
/// Demand the up-to-date value, returning `fallback` when encountering an active
/// recursive cycle. Aborts on cycle when `fallback` is `None`.
pub fn[T] LazyMemo::get_cycle(self : LazyMemo[T], fallback : T?) -> T {
  self.graph.check_read_guard(self.id, "LazyMemo::get")
  if self.graph.topo.live(self.id, self.generation) {
    if !self.graph.topo.read_cycle(self.id) {
      return match fallback {
        Some(v) => v
        None => abort("cycle detected in lazy memo")
      }
    }
  }
  match self.value {
    Some(v) => v
    None => abort("lazy memo read before it produced a value")
  }
}

///|
/// Return the last cached value without forcing evaluation or tracking.
pub fn[T] LazyMemo::peek(self : LazyMemo[T]) -> T? {
  self.value
}

///|
/// Return the underlying arena node id of this lazy memo.
pub fn[T] LazyMemo::id(self : LazyMemo[T]) -> Int32 {
  self.id
}

///|
/// Observe a pure projection `project(value)` without allocating an extra graph node.
pub fn[T, U : Eq] LazyMemo::select(self : LazyMemo[T], project : (T) -> U) -> U {
  self.select_with(project, same=(a, b) => a == b)
}

///|
/// Observe a pure projection `project(value)` using custom equality `same`.
pub fn[T, U] LazyMemo::select_with(
  self : LazyMemo[T],
  project : (T) -> U,
  same~ : (U, U) -> Bool,
) -> U {
  let live = self.graph.topo.live(self.id, self.generation)
  if live {
    if !self.graph.topo.ensure_memo_cycle(self.id) {
      abort("cycle detected in lazy memo")
    }
  }
  let v = match self.value {
    Some(v) => v
    None => abort("lazy memo read before it produced a value")
  }
  let topo = self.graph.topo
  if topo.listener() < 0 {
    self.graph.check_read_guard(self.id, "LazyMemo::select")
  }
  let projected = {
    let prev = topo.set_listener(@ReactiveTopology.NONE)
    defer ignore(topo.set_listener(prev))
    project(v)
  }
  if live && topo.listener() >= 0 {
    topo.track_projected(self.id, () => {
      match self.value {
        Some(cur) => {
          let next = {
            let prev = topo.set_listener(@ReactiveTopology.NONE)
            defer ignore(topo.set_listener(prev))
            project(cur)
          }
          !same(next, projected)
        }
        None => true
      }
    })
  }
  projected
}

///|
/// Return a read-only `ReadSignal[T]` view backed by this lazy memo.
pub fn[T] LazyMemo::as_read(self : LazyMemo[T]) -> ReadSignal[T] {
  {
    graph: self.graph,
    read_fn: () => self.get(),
    peek_fn: () => {
      match self.value {
        Some(v) => v
        None => self.get()
      }
    },
    select_node: Some(
      (self.id, () => self.graph.topo.live(self.id, self.generation)),
    ),
  }
}
