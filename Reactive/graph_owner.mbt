/// - **Overlay**: raii-async — Typed reactive `Graph`, `Owner` scopes (with `park`/`unpark`), lexical `ContextKey[T]`, effects, and ambient default-graph helpers.

///|
/// Re-exported telemetry and node-kind types from `ReactiveTopology`.
pub using @ReactiveTopology {type Kind, type Stats, type NodeInfo}

///|
/// Return the semantic version of `opraying/reactive`.
pub fn version() -> String {
  "0.1.8"
}

///|
/// Handle to a running reactive effect (alias of `Owner`; call `.dispose()` to stop).
pub type ReactiveEffect = Owner

///|
/// Isolated reactive dependency graph managing typed signals, memos, lazy memos,
/// effects, lexical contexts, and hierarchical ownership scopes.
pub struct Graph {
  priv topo : @ReactiveTopology.Topology
  priv mut causal : CausalRing
  priv mut strict_read_depth : Int32
  priv mut untracked_depth : Int32
  priv mut strict_abort : Bool
  priv mut strict_handler : ((UntrackedRead) -> Unit)?
  priv untracked_reads : Array[UntrackedRead]
}

///|
let default_graph_cell : Ref[Graph?] = Ref(None)

///|
/// Create a fresh isolated reactive `Graph`.
pub fn Graph::new() -> Graph {
  {
    topo: @ReactiveTopology.Topology::new(),
    causal: CausalRing::new(enabled=false),
    strict_read_depth: 0,
    untracked_depth: 0,
    strict_abort: false,
    strict_handler: None,
    untracked_reads: [],
  }
}

///|
/// Return the process-default reactive `Graph` (used by standalone `Signal::new`
/// and ambient helpers).
pub fn Graph::default_graph() -> Graph {
  match default_graph_cell.val {
    Some(g) => g
    None => {
      let g = Graph::new()
      default_graph_cell.val = Some(g)
      g
    }
  }
}

///|
/// Return the underlying value-free `Topology` for low-level embedders or telemetry.
pub fn Graph::topology(self : Graph) -> @ReactiveTopology.Topology {
  self.topo
}

///|
/// Call `hook` once after each top-level dirty flush (e.g. to request a UI
/// frame) until the returned function is called. Every window drawn from the
/// graph has its own hook.
pub fn Graph::on_schedule(self : Graph, hook : () -> Unit) -> () -> Unit {
  self.topo.on_schedule(hook)
}

///|
/// Group multiple signal writes into a single glitch-free flush; guarantees
/// flushing even if `f` raises.
pub fn[R] Graph::batch(self : Graph, f : () -> R raise?) -> R raise? {
  self.topo.batch(f)
}

///|
/// Run `f` without tracking reactive reads in the enclosing observer, restoring
/// tracking even if `f` raises.
pub fn[R] Graph::untrack(self : Graph, f : () -> R raise?) -> R raise? {
  self.untracked_depth = @ReactiveKernel.depth_inc(self.untracked_depth)
  defer {
    self.untracked_depth = @ReactiveKernel.depth_dec_saturating(
      self.untracked_depth,
    )
  }
  self.topo.untrack(f)
}

///|
/// Run `f` completely detached from any active owner or observer so allocated
/// signals live with the graph instead of an incidental enclosing component.
#locals(f)
pub fn[R] Graph::unowned(self : Graph, f : () -> R raise?) -> R raise? {
  let saved = self.topo.enter_owner(@ReactiveTopology.NONE)
  let prev_listener = self.topo.set_listener(@ReactiveTopology.NONE)
  defer {
    self.topo.leave_owner(saved)
    ignore(self.topo.set_listener(prev_listener))
  }
  f()
}

///|
/// Handle to a reactive ownership scope (root, child scope, effect, or memo).
#valtype
pub struct Owner {
  priv topo : @ReactiveTopology.Topology
  priv id : Int32
  priv generation : Int32
}

///|
fn Graph::owner_handle(self : Graph, id : Int32) -> Owner {
  {
    topo: self.topo,
    id,
    generation: if id >= 0 {
      self.topo.generation(id)
    } else {
      0
    },
  }
}

///|
/// Dispose this owner, cascading LIFO cleanups and disposing all owned children.
/// Stale or already-disposed handles are a safe no-op.
pub fn Owner::dispose(self : Owner) -> Unit {
  if self.topo.live(self.id, self.generation) {
    self.topo.dispose_owner(self.id)
  }
}

///|
/// Return whether this owner is still live and not disposed.
pub fn Owner::is_live(self : Owner) -> Bool {
  self.topo.live(self.id, self.generation) && !self.topo.disposed(self.id)
}

///|
/// Freeze computations owned under this owner (e.g. an offscreen keep-alive view)
/// without disposing its state.
pub fn Owner::park(self : Owner) -> Unit {
  if self.is_live() {
    self.topo.park(self.id)
  }
}

///|
/// Resume a parked owner and flush any dirty computations deferred while parked.
pub fn Owner::unpark(self : Owner) -> Unit {
  if self.is_live() {
    self.topo.unpark(self.id)
  }
}

///|
/// Return whether this owner is currently parked.
pub fn Owner::is_parked(self : Owner) -> Bool {
  self.is_live() && self.topo.is_parked(self.id)
}

///|
/// Return the underlying arena node id of this owner.
pub fn Owner::id(self : Owner) -> Int32 {
  self.id
}

///|
/// Run `f` inside a new detached root scope; call `owner.dispose()` to tear it down.
pub fn[R] Graph::root(self : Graph, f : () -> R raise?) -> (Owner, R) raise? {
  let (id, r) = self.topo.with_root(f)
  (self.owner_handle(id), r)
}

///|
/// Create a child `Owner` scope owned by the current owner (disposed automatically
/// with its parent or manually via `owner.dispose()`) and execute `body(owner)`.
pub fn[R] Graph::with_owner(
  self : Graph,
  body : (Owner) -> R raise?,
) -> R raise? {
  self.topo.with_owned_scope(id => body(self.owner_handle(id)))
}

///|
/// Execute `f` temporarily under `owner` (untracked). If `owner` is disposed,
/// `f` runs unowned.
pub fn[R] Graph::run_with_owner(
  self : Graph,
  owner : Owner,
  f : () -> R raise?,
) -> R raise? {
  let id = if owner.is_live() { owner.id } else { @ReactiveTopology.NONE }
  self.topo.with_owner(id, f)
}

///|
/// Dispose `owner` and its owned subtree.
pub fn Graph::dispose_owner(self : Graph, owner : Owner) -> Unit {
  ignore(self)
  owner.dispose()
}

///|
/// Return the currently active owner, if any live owner is active.
pub fn Graph::current_owner(self : Graph) -> Owner? {
  if self.topo.has_owner() {
    Some(self.owner_handle(self.topo.owner()))
  } else {
    None
  }
}

///|
/// Return whether a live owner is currently active on `self`.
pub fn Graph::has_owner(self : Graph) -> Bool {
  self.topo.has_owner()
}

///|
/// Register a cleanup callback attached to the current owner (runs before rerun
/// and on disposal, LIFO).
pub fn Graph::on_cleanup(self : Graph, cleanup : () -> Unit) -> Unit {
  ignore(self.topo.on_cleanup(cleanup))
}

///|
/// Register a user effect that runs after render effects settle and re-runs
/// whenever its tracked dependencies change.
pub fn Graph::effect(self : Graph, body : () -> Unit) -> Owner {
  self.owner_handle(
    self.topo.effect_node(@ReactiveTopology.UserEffect, () => {
      body()
      @ReactiveTopology.Same
    }),
  )
}

///|
/// Register a fallible user effect whose raised errors are captured in
/// `Graph::take_failures()`.
pub fn Graph::try_effect(self : Graph, body : () -> Unit raise) -> Owner {
  self.owner_handle(
    self.topo.effect_node(@ReactiveTopology.UserEffect, () => {
      body() catch {
        e => return @ReactiveTopology.Failed(e)
      }
      @ReactiveTopology.Same
    }),
  )
}

///|
/// Register a render effect that runs immediately and before user effects in each
/// update round. UI/DOM/native view bindings should use `render_effect`.
pub fn Graph::render_effect(self : Graph, body : () -> Unit) -> Owner {
  self.owner_handle(
    self.topo.effect_node(@ReactiveTopology.Effect, () => {
      body()
      @ReactiveTopology.Same
    }),
  )
}

///|
/// Register a fallible render effect whose raised errors are captured in
/// `Graph::take_failures()`.
pub fn Graph::try_render_effect(self : Graph, body : () -> Unit raise) -> Owner {
  self.owner_handle(
    self.topo.effect_node(@ReactiveTopology.Effect, () => {
      body() catch {
        e => return @ReactiveTopology.Failed(e)
      }
      @ReactiveTopology.Same
    }),
  )
}

///|
/// Return cumulative 64-bit runtime telemetry for this graph.
pub fn Graph::stats(self : Graph) -> Stats {
  self.topo.stats()
}

///|
/// Reset cumulative telemetry counters on this graph to zero.
pub fn Graph::reset_stats(self : Graph) -> Unit {
  self.topo.reset_stats()
}

///|
/// Return a detached metadata snapshot of all non-free nodes in this graph.
pub fn Graph::snapshot(self : Graph) -> Array[NodeInfo] {
  self.topo.snapshot()
}

///|
/// Drain and return errors captured from fallible memos or effects.
pub fn Graph::take_failures(self : Graph) -> Array[(Int32, Error)] {
  self.topo.take_failures()
}

///|
/// Return the number of currently buffered computation failures.
pub fn Graph::failure_count(self : Graph) -> Int32 {
  self.topo.failure_count()
}

///|
/// Clear all buffered computation failures.
pub fn Graph::clear_failures(self : Graph) -> Unit {
  self.topo.clear_failures()
}

///|
/// Return whether a flush exceeded the runaway loop threshold since the last check.
pub fn Graph::take_runaway(self : Graph) -> Bool {
  self.topo.take_runaway()
}

///|
let next_context_key : Ref[Int32] = Ref(0)

///|
fn alloc_context_key_id() -> Int32 {
  next_context_key.val += 1
  next_context_key.val
}

///|
/// Typed lexical context key scoped to the reactive `Owner` hierarchy.
/// Recycles released slot ids so long-lived apps never exhaust slot counters.
pub struct ContextKey[T] {
  priv id : Int32
  priv values : Array[T?]
  priv free_slots : Array[Int32]
  priv mut next_slot : Int32
  priv default : T?
}

///|
/// Create a new `ContextKey[T]` with an optional fallback `default` value.
pub fn[T] ContextKey::new(default? : T) -> ContextKey[T] {
  {
    id: alloc_context_key_id(),
    values: [],
    free_slots: [],
    next_slot: 1,
    default,
  }
}

///|
/// Bind `value` for `key` on the current owner (visible to descendants).
/// Returns `false` when no live owner is active.
pub fn[T] Graph::provide(self : Graph, key : ContextKey[T], value : T) -> Bool {
  if !self.topo.has_owner() {
    return false
  }
  let slot = match key.free_slots.pop() {
    Some(reused) => reused
    None => {
      let s = key.next_slot
      key.next_slot += 1
      s
    }
  }
  let idx = slot - 1
  if idx == key.values.length() {
    key.values.push(Some(value))
  } else {
    key.values[idx] = Some(value)
  }
  let ok = self.topo.provide_frame(key.id, slot, () => {
    key.values[idx] = None
    key.free_slots.push(slot)
  })
  if !ok {
    key.values[idx] = None
    key.free_slots.push(slot)
  }
  ok
}

///|
/// Read the innermost value bound to `key` along the current owner chain,
/// falling back to `key`'s default if provided.
pub fn[T] Graph::use_context(self : Graph, key : ContextKey[T]) -> T? {
  match self.topo.lookup_frame(key.id) {
    Some(slot) => {
      let idx = slot - 1
      if idx >= 0 && idx < key.values.length() {
        key.values[idx]
      } else {
        None
      }
    }
    None => key.default
  }
}

///|
/// Batch signal writes on `Graph::default_graph()`.
pub fn[R] batch(f : () -> R raise?) -> R raise? {
  Graph::default_graph().batch(f)
}

///|
/// Run `f` untracked on `Graph::default_graph()`.
pub fn[R] untrack(f : () -> R raise?) -> R raise? {
  Graph::default_graph().untrack(f)
}

///|
/// Run `f` detached from any active owner on `Graph::default_graph()`.
pub fn[R] unowned(f : () -> R raise?) -> R raise? {
  Graph::default_graph().unowned(f)
}

///|
/// Run `f` in a new detached root on `Graph::default_graph()`.
pub fn[R] with_root(f : () -> R raise?) -> (Owner, R) raise? {
  Graph::default_graph().root(f)
}

///|
/// Create a child owner scope on `Graph::default_graph()`.
pub fn[R] with_owner(body : (Owner) -> R raise?) -> R raise? {
  Graph::default_graph().with_owner(body)
}

///|
/// Create a user effect on `Graph::default_graph()`.
pub fn create_effect(body : () -> Unit) -> Owner {
  Graph::default_graph().effect(body)
}

///|
/// Create a render effect on `Graph::default_graph()`.
pub fn create_render_effect(body : () -> Unit) -> Owner {
  Graph::default_graph().render_effect(body)
}

///|
/// Register a cleanup on the current owner of `Graph::default_graph()`.
pub fn on_cleanup(cleanup : () -> Unit) -> Unit {
  Graph::default_graph().on_cleanup(cleanup)
}

///|
/// Provide `value` for `key` on the current owner of `Graph::default_graph()`.
pub fn[T] provide_context(key : ContextKey[T], value : T) -> Bool {
  Graph::default_graph().provide(key, value)
}

///|
/// Read `key` from the current owner chain of `Graph::default_graph()`.
pub fn[T] use_context(key : ContextKey[T]) -> T? {
  Graph::default_graph().use_context(key)
}
