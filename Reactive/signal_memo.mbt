/// - **Overlay**: higher-order — Typed `Signal[T]`, `Memo[T]`, and unified read-only `ReadSignal[T]` with zero-node projection reads and imperative subscriptions.

///|
let next_sub_id : Ref[Int32] = Ref(1)

///|
fn alloc_sub_id() -> Int32 {
  let id = next_sub_id.val
  next_sub_id.val = id + 1
  id
}

///|
/// Writable reactive state cell. Reads inside memos/effects track dependencies
/// automatically; writes notify observers only when the value changes.
pub struct Signal[T] {
  priv graph : Graph
  priv id : Int32
  priv generation : Int32
  priv mut value : T
  priv same : (T, T) -> Bool
  priv mut listeners : Array[(Int32, (T) -> Unit)]?
}

///|
#inline(never)
fn[T] abort_reactive(msg : String) -> T {
  abort(msg)
}

///|
#inline(never)
fn Graph::record_signal_change(self : Graph, id : Int32) -> Unit {
  ignore(self.causal.record_consequence(StateChange, label="signal#\{id}"))
}

///|
fn[T] Graph::unowned_signal_with(
  self : Graph,
  value : T,
  same : (T, T) -> Bool,
) -> Signal[T] {
  let saved = self.topo.enter_owner(@ReactiveTopology.NONE)
  let prev_listener = self.topo.set_listener(@ReactiveTopology.NONE)
  defer {
    self.topo.leave_owner(saved)
    ignore(self.topo.set_listener(prev_listener))
  }
  self.signal_with(value, same~)
}

///|
/// Create a standalone unowned `Signal[T]` on `Graph::default_graph()` using `Eq`.
/// Because standalone signals are created unowned, they are never accidentally
/// disposed when constructed inside a transient component render.
pub fn[T : Eq] Signal::new(value : T) -> Signal[T] {
  Graph::default_graph().unowned_signal_with(value, (a, b) => a == b)
}

///|
/// Create a standalone unowned `Signal[T]` on `Graph::default_graph()` with custom equality `same`.
pub fn[T] Signal::new_with(value : T, same~ : (T, T) -> Bool) -> Signal[T] {
  Graph::default_graph().unowned_signal_with(value, same)
}

///|
/// Create a `Signal[T]` owned by the current owner on `self` using `Eq` comparison.
pub fn[T : Eq] Graph::signal(self : Graph, value : T) -> Signal[T] {
  self.signal_with(value, same=(a, b) => a == b)
}

///|
/// Create a `Signal[T]` owned by the current owner on `self` with custom equality `same`.
#owned(value, same)
pub fn[T] Graph::signal_with(
  self : Graph,
  value : T,
  same~ : (T, T) -> Bool,
) -> Signal[T] {
  let id = self.topo.owned_signal_node()
  {
    graph: self,
    id,
    generation: self.topo.generation(id),
    value,
    same,
    listeners: None,
  }
}

///|
/// Return whether this signal is still live (its owner has not been disposed).
pub fn[T] Signal::is_live(self : Signal[T]) -> Bool {
  self.graph.topo.live(self.id, self.generation)
}

///|
/// Read and track the signal value; returns `None` if its owner was disposed.
pub fn[T] Signal::try_get(self : Signal[T]) -> T? {
  if !self.is_live() {
    return None
  }
  self.graph.check_read_guard(self.id, "Signal::try_get")
  self.graph.topo.read(self.id)
  Some(self.value)
}

///|
/// Read and track the signal value. Aborts if its owner was disposed.
#inline
pub fn[T] Signal::get(self : Signal[T]) -> T {
  if !self.is_live() {
    abort_reactive("signal read after its owner was disposed")
  }
  self.graph.check_read_guard(self.id, "Signal::get")
  self.graph.topo.read(self.id)
  self.value
}

///|
/// Read the current signal value without tracking a reactive dependency.
#inline
pub fn[T] Signal::peek(self : Signal[T]) -> T {
  self.value
}

///|
/// Write `next` to the signal; returns `false` if equal or already disposed.
#owned(next)
pub fn[T] Signal::try_set(self : Signal[T], next : T) -> Bool {
  if !self.is_live() || (self.same)(self.value, next) {
    return false
  }
  self.value = next
  if self.graph.causal.is_enabled() {
    self.graph.record_signal_change(self.id)
  }
  match self.listeners {
    Some(list) if !list.is_empty() =>
      if list.length() == 1 {
        (list[0].1)(next)
      } else {
        let snapshot = list.copy()
        for entry in snapshot {
          (entry.1)(next)
        }
      }
    _ => ()
  }
  self.graph.topo.notify(self.id)
  self.graph.topo.trigger_schedule()
  true
}

///|
/// Write `next` to the signal; returns whether the value changed.
/// Aborts if its owner was disposed.
#inline
#owned(next)
pub fn[T] Signal::set(self : Signal[T], next : T) -> Bool {
  if !self.is_live() {
    abort_reactive("signal written after its owner was disposed")
  }
  self.try_set(next)
}

///|
/// Transform the signal in place with `f(current)`; returns whether it changed.
#locals(f)
pub fn[T] Signal::update(self : Signal[T], f : (T) -> T) -> Bool {
  self.set(f(self.value))
}

///|
/// Return the underlying arena node id of this signal.
pub fn[T] Signal::id(self : Signal[T]) -> Int32 {
  self.id
}

///|
/// Observe a pure projection `project(value)` without allocating an extra `Memo`.
/// Writes that leave the projected `U` equal prune notification before waking the observer.
pub fn[T, U : Eq] Signal::select(self : Signal[T], project : (T) -> U) -> U {
  self.select_with(project, same=(a, b) => a == b)
}

///|
/// Observe a pure projection `project(value)` using custom equality `same`.
pub fn[T, U] Signal::select_with(
  self : Signal[T],
  project : (T) -> U,
  same~ : (U, U) -> Bool,
) -> U {
  if !self.is_live() {
    abort("signal read after its owner was disposed")
  }
  let topo = self.graph.topo
  if topo.listener() < 0 {
    self.graph.check_read_guard(self.id, "Signal::select")
  }
  let projected = {
    let prev = topo.set_listener(@ReactiveTopology.NONE)
    defer ignore(topo.set_listener(prev))
    project(self.value)
  }
  if topo.listener() >= 0 {
    topo.track_projected(self.id, () => {
      let next = {
        let prev = topo.set_listener(@ReactiveTopology.NONE)
        defer ignore(topo.set_listener(prev))
        project(self.value)
      }
      !same(next, projected)
    })
  }
  projected
}

///|
/// Attach an imperative change callback to this signal and return an idempotent
/// unsubscribe closure. Ideal for bridging signals into async queues or streams.
pub fn[T] Signal::subscribe(
  self : Signal[T],
  on_change : (T) -> Unit,
) -> () -> Unit {
  if !self.is_live() {
    return () => ()
  }
  let sid = alloc_sub_id()
  match self.listeners {
    Some(list) => list.push((sid, on_change))
    None => {
      self.listeners = Some([(sid, on_change)])
      self.graph.topo.set_on_release(self.id, Some(() => self.listeners = None))
    }
  }
  () => {
    match self.listeners {
      Some(list) => {
        list.retain(e => e.0 != sid)
        if list.is_empty() {
          self.listeners = None
          if self.is_live() {
            self.graph.topo.set_on_release(self.id, None)
          }
        }
      }
      None => ()
    }
  }
}

///|
/// Return a read-only `ReadSignal[T]` view backed by this signal.
pub fn[T] Signal::read_only(self : Signal[T]) -> ReadSignal[T] {
  {
    graph: self.graph,
    read_fn: () => self.get(),
    peek_fn: () => self.peek(),
    select_node: Some((self.id, () => self.is_live())),
  }
}

///|
/// Eager cached derived computation with glitch-free topological scheduling.
pub struct Memo[T] {
  priv graph : Graph
  priv mut id : Int32
  priv mut generation : Int32
  priv mut value : T?
}

///|
/// Create a standalone `Memo[T]` on `Graph::default_graph()` using `Eq`.
pub fn[T : Eq] Memo::new(compute : () -> T) -> Memo[T] {
  Graph::default_graph().memo(compute)
}

///|
/// Create a standalone `Memo[T]` on `Graph::default_graph()` with custom equality `same`.
pub fn[T] Memo::new_with(compute : () -> T, same~ : (T, T) -> Bool) -> Memo[T] {
  Graph::default_graph().memo_with(compute, same~)
}

///|
/// Create an eager `Memo[T]` under the current owner using `Eq` comparison.
pub fn[T : Eq] Graph::memo(self : Graph, compute : () -> T) -> Memo[T] {
  self.memo_with(compute, same=(a, b) => a == b)
}

///|
/// Create an eager `Memo[T]` under the current owner with custom equality `same`.
pub fn[T] Graph::memo_with(
  self : Graph,
  compute : () -> T,
  same~ : (T, T) -> Bool,
) -> Memo[T] {
  let cell : Memo[T] = {
    graph: self,
    id: @ReactiveTopology.NONE,
    generation: 0,
    value: None,
  }
  let id = self.topo.memo_node(() => {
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
/// Create a fallible eager `Memo[T]` whose errors are captured in `Graph::take_failures()`.
pub fn[T : Eq] Graph::try_memo(
  self : Graph,
  compute : () -> T raise,
) -> Memo[T] {
  self.try_memo_with(compute, same=(a, b) => a == b)
}

///|
/// Create a fallible eager `Memo[T]` with custom equality `same`.
pub fn[T] Graph::try_memo_with(
  self : Graph,
  compute : () -> T raise,
  same~ : (T, T) -> Bool,
) -> Memo[T] {
  let cell : Memo[T] = {
    graph: self,
    id: @ReactiveTopology.NONE,
    generation: 0,
    value: None,
  }
  let id = self.topo.memo_node(() => {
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
/// Read the up-to-date memoized value and track a dependency in the active observer.
#inline
pub fn[T] Memo::get(self : Memo[T]) -> T {
  self.graph.check_read_guard(self.id, "Memo::get")
  if self.graph.topo.live(self.id, self.generation) {
    self.graph.topo.read(self.id)
  }
  match self.value {
    Some(v) => v
    None => abort_reactive("memo read before it produced a value")
  }
}

///|
/// Read the last cached value without updating or tracking (`None` if initial run failed).
#inline
pub fn[T] Memo::peek(self : Memo[T]) -> T? {
  self.value
}

///|
/// Return the underlying arena node id of this memo.
pub fn[T] Memo::id(self : Memo[T]) -> Int32 {
  self.id
}

///|
/// Observe a pure projection `project(value)` without allocating an extra graph node.
pub fn[T, U : Eq] Memo::select(self : Memo[T], project : (T) -> U) -> U {
  self.select_with(project, same=(a, b) => a == b)
}

///|
/// Observe a pure projection `project(value)` using custom equality `same`.
pub fn[T, U] Memo::select_with(
  self : Memo[T],
  project : (T) -> U,
  same~ : (U, U) -> Bool,
) -> U {
  let live = self.graph.topo.live(self.id, self.generation)
  if live {
    ignore(self.graph.topo.ensure_memo(self.id, false))
  }
  let v = match self.value {
    Some(v) => v
    None => abort("memo read before it produced a value")
  }
  let topo = self.graph.topo
  if topo.listener() < 0 {
    self.graph.check_read_guard(self.id, "Memo::select")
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
/// Return a read-only `ReadSignal[T]` view backed by this memo.
pub fn[T] Memo::as_read(self : Memo[T]) -> ReadSignal[T] {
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

///|
/// Unified read-only reactive source (can wrap a `Signal`, `Memo`, `LazyMemo`,
/// constant, or custom reactive getter). Designed for UI component props.
pub struct ReadSignal[T] {
  priv graph : Graph
  priv read_fn : () -> T
  priv peek_fn : () -> T
  priv select_node : (Int32, () -> Bool)?
}

///|
/// Create a constant `ReadSignal[T]` that tracks no reactive dependencies.
pub fn[T] ReadSignal::constant(value : T) -> ReadSignal[T] {
  {
    graph: Graph::default_graph(),
    read_fn: () => value,
    peek_fn: () => value,
    select_node: None,
  }
}

///|
/// Create a `ReadSignal[T]` from explicit tracked `read` and untracked `peek` closures.
pub fn[T] ReadSignal::from_fn(
  read : () -> T,
  peek~ : () -> T,
  graph? : Graph,
) -> ReadSignal[T] {
  {
    graph: graph.unwrap_or_else(() => Graph::default_graph()),
    read_fn: read,
    peek_fn: peek,
    select_node: None,
  }
}

///|
/// Read the current value, tracking dependencies in the active observer.
#inline
pub fn[T] ReadSignal::get(self : ReadSignal[T]) -> T {
  (self.read_fn)()
}

///|
/// Read the current value without tracking dependencies.
pub fn[T] ReadSignal::peek(self : ReadSignal[T]) -> T {
  (self.peek_fn)()
}

///|
/// Observe a pure projection `project(value)` with `Eq` pruning when backed by a graph node.
pub fn[T, U : Eq] ReadSignal::select(
  self : ReadSignal[T],
  project : (T) -> U,
) -> U {
  self.select_with(project, same=(a, b) => a == b)
}

///|
/// Observe a pure projection `project(value)` with custom equality `same`.
pub fn[T, U] ReadSignal::select_with(
  self : ReadSignal[T],
  project : (T) -> U,
  same~ : (U, U) -> Bool,
) -> U {
  match self.select_node {
    Some((nid, is_live)) => {
      let live = is_live()
      if live {
        ignore(self.graph.topo.ensure_memo(nid, false))
      }
      let topo = self.graph.topo
      if topo.listener() < 0 {
        self.graph.check_read_guard(nid, "ReadSignal::select")
      }
      let projected = {
        let prev = topo.set_listener(@ReactiveTopology.NONE)
        defer ignore(topo.set_listener(prev))
        project((self.peek_fn)())
      }
      if live && topo.listener() >= 0 {
        let peek_fn = self.peek_fn
        topo.track_projected(nid, () => {
          let next = {
            let prev = topo.set_listener(@ReactiveTopology.NONE)
            defer ignore(topo.set_listener(prev))
            project(peek_fn())
          }
          !same(next, projected)
        })
      }
      projected
    }
    None => project((self.read_fn)())
  }
}

///|
/// Derive a transformed `ReadSignal[U]` without allocating an intermediate graph node.
pub fn[T, U] ReadSignal::map(
  self : ReadSignal[T],
  f : (T) -> U,
) -> ReadSignal[U] {
  {
    graph: self.graph,
    read_fn: () => f((self.read_fn)()),
    peek_fn: () => f((self.peek_fn)()),
    select_node: None,
  }
}
