/// - **Overlay**: raii-async — Arena allocation, owner lifecycle, context frames, failure tracking, and host schedule hooks.

///|
/// Create an empty reactive `Topology`.
pub fn Topology::new() -> Topology {
  {
    nodes: [],
    free: [],
    seen_stamp: [],
    next_seen_stamp: 0L,
    listener: NONE,
    owner: NONE,
    updates: None,
    effects: None,
    exec: 0L,
    runs: 0L,
    failures: [],
    runaway: false,
    parked_count: 0,
    dirty_stack: [],
    ancestors_buf: [],
    queue_pool: [],
    schedule_hooks: [],
    notified_in_round: false,
    stats_evaluations: 0L,
    stats_cache_hits: 0L,
    stats_dirtyings: 0L,
    stats_cleanings: 0L,
    stats_projection_prunes: 0L,
    stats_edge_reuses: 0L,
    stats_edge_allocs: 0L,
    stats_disposals: 0L,
  }
}

///|
/// Call `hook` once after each top-level dirty flush (e.g. to request a UI
/// animation frame) until the returned function is called. Every root drawn
/// from the same topology has its own hook.
#owned(hook)
pub fn Topology::on_schedule(self : Topology, hook : () -> Unit) -> () -> Unit {
  // A box of its own: the same function may be given twice.
  let entry = Ref(hook)
  self.schedule_hooks.push(entry)
  () => self.schedule_hooks.retain(other => !physical_equal(other, entry))
}

///|
/// Signal that host-observable reactive state changed. Invokes the installed
/// schedule hooks immediately outside a round, or once when the active round ends.
pub fn Topology::trigger_schedule(self : Topology) -> Unit {
  if self.updates is Some(_) || self.effects is Some(_) {
    self.notified_in_round = true
  } else {
    self.run_schedule_hooks()
  }
}

///|
fn Topology::run_schedule_hooks(self : Topology) -> Unit {
  match self.schedule_hooks {
    [] => ()
    [only] => (only.val)()
    // A hook may take itself or another one out.
    many =>
      for hook in many.copy() {
        (hook.val)()
      }
  }
}

///|
fn Topology::take_queue(self : Topology) -> Array[NodeEntry] {
  match self.queue_pool.pop() {
    Some(q) => q
    None => []
  }
}

///|
fn Topology::recycle_queue(self : Topology, q : Array[NodeEntry]) -> Unit {
  if self.queue_pool.length() < 8 {
    q.clear()
    self.queue_pool.push(q)
  }
}

///|
fn Topology::alloc(self : Topology, kind : Kind) -> Int32 {
  match self.free.pop() {
    Some(id) => {
      let n = self.nodes[id]
      n.reset(kind, @ReactiveKernel.generation_next(n.generation))
      self.seen_stamp[id] = -1L
      id
    }
    None => {
      self.nodes.push(Node::new(kind, 1))
      self.seen_stamp.push(-1L)
      self.nodes.length() - 1
    }
  }
}

///|
/// Allocate a handle-owned signal node released via `Topology::drop_handle`.
pub fn Topology::signal_node(self : Topology) -> Int32 {
  let id = self.alloc(Signal)
  self.nodes[id].set_handle(true)
  id
}

///|
/// Allocate a signal node owned by the active owner (or living with the topology
/// when unowned). Under `DISPOSED`, releases the slot immediately.
pub fn Topology::owned_signal_node(self : Topology) -> Int32 {
  let id = self.alloc(Signal)
  let owner = self.owner
  if owner == DISPOSED || (is_node(owner) && !self.is_live_owner(owner)) {
    self.release(id)
  } else if self.is_live_owner(owner) {
    let gen = self.nodes[id].generation
    self.nodes[id].owner = owner
    self.nodes[id].owner_slot = self.nodes[owner].push_owned(id, gen)
  }
  id
}

///|
fn Topology::computation(
  self : Topology,
  kind : Kind,
  run : () -> Outcome,
  on_release : (() -> Unit)?,
) -> Int32 {
  let id = self.alloc(kind)
  let owner = self.owner
  let context = self.context_of(owner)
  let n = self.nodes[id]
  n.run = Some(run)
  n.on_release = on_release
  n.state = STALE
  let live_owner = self.is_live_owner(owner)
  n.owner = if live_owner { owner } else { NONE }
  n.context = context
  if live_owner {
    n.owner_slot = self.nodes[owner].push_owned(id, n.generation)
  }
  id
}

///|
fn Topology::root_node(self : Topology, owned_by_parent : Bool) -> Int32 {
  let current = self.owner
  let id = self.alloc(Root)
  let context = self.context_of(current)
  let n = self.nodes[id]
  let live_owner = self.is_live_owner(current)
  n.owner = if live_owner { current } else { NONE }
  n.context = context
  if owned_by_parent && live_owner {
    n.owner_slot = self.nodes[current].push_owned(id, n.generation)
  }
  id
}

///|
/// Return the context frame chain visible to `owner`, innermost first.
pub fn Topology::context_of(self : Topology, owner : Int32) -> Frame? {
  if !self.is_live_owner(owner) {
    return None
  }
  self.nodes[owner].context
}

///|
/// Return the context frame chain visible to the current owner, innermost first.
pub fn Topology::context(self : Topology) -> Frame? {
  self.context_of(self.owner)
}

///|
/// Attach a lexical context frame `(key, slot)` onto the current owner.
/// Runs `release` when the owner is freed (or immediately if no owner is active).
pub fn Topology::provide_frame(
  self : Topology,
  key : Int32,
  slot : Int32,
  release : () -> Unit,
) -> Bool {
  let owner = self.owner
  if !self.is_live_owner(owner) {
    release()
    return false
  }
  let parent = self.nodes[owner].context
  self.nodes[owner].context = Some({
    parent,
    key,
    slot,
    origin: owner,
    release,
  })
  true
}

///|
/// Look up the innermost slot bound to `key` along the current owner's context chain.
pub fn Topology::lookup_frame(self : Topology, key : Int32) -> Int32? {
  for frame = self.context() {
    match frame {
      None => break None
      Some(f) =>
        if f.key == key {
          break Some(f.slot)
        } else {
          continue f.parent
        }
    }
  }
}

///|
/// Return whether the generation-tagged handle `(id, generation)` still names a live node.
#inline
pub fn Topology::live(self : Topology, id : Int32, generation : Int32) -> Bool {
  id >= 0 &&
  id < self.nodes.length() &&
  self.nodes[id].generation == generation &&
  self.nodes[id].kind != Free
}

///|
/// Return `(active_slots, total_allocated_slots)` for this arena.
pub fn Topology::slots(self : Topology) -> (Int32, Int32) {
  (self.nodes.length() - self.free.length(), self.nodes.length())
}

///|
/// Return the current generation counter of node slot `id`.
pub fn Topology::generation(self : Topology, id : Int32) -> Int32 {
  self.nodes[id].generation
}

///|
/// Return the parent owner id of node `id` (or `NONE`).
pub fn Topology::parent(self : Topology, id : Int32) -> Int32 {
  self.nodes[id].owner
}

///|
/// Return the `Kind` of node `id`.
pub fn Topology::kind(self : Topology, id : Int32) -> Kind {
  self.nodes[id].kind
}

///|
/// Return whether node `id` has been disposed.
pub fn Topology::disposed(self : Topology, id : Int32) -> Bool {
  self.nodes[id].is_disposed()
}

///|
/// Return the number of active downstream observers subscribed to node `id`.
pub fn Topology::observer_count(self : Topology, id : Int32) -> Int32 {
  self.nodes[id].obs.length()
}

///|
/// Return whether computation node `id` is currently executing on the stack.
pub fn Topology::is_running(self : Topology, id : Int32) -> Bool {
  is_node(id) && id < self.nodes.length() && self.nodes[id].is_running()
}

///|
/// Return whether computation node `id` has completed at least one evaluation.
pub fn Topology::has_run(self : Topology, id : Int32) -> Bool {
  is_node(id) && id < self.nodes.length() && self.nodes[id].updated_at >= 0L
}

///|
/// Mark node `id` as externally referenced by a handle until `drop_handle`.
pub fn Topology::set_handle(self : Topology, id : Int32) -> Unit {
  self.nodes[id].set_handle(true)
}

///|
/// Release an external handle to node `id`, freeing signals, disposed nodes,
/// or unowned unobserved memos safely (idempotent against double-drop).
pub fn Topology::drop_handle(self : Topology, id : Int32) -> Unit {
  if !is_node(id) || id >= self.nodes.length() {
    return
  }
  let n = self.nodes[id]
  if n.kind == Free {
    return
  }
  n.set_handle(false)
  if n.kind == Signal || n.is_disposed() {
    self.unlink_observers(id)
    self.release(id)
  } else if n.owner == NONE && n.kind == Memo && n.obs.length() == 0 {
    self.dispose(id)
  }
}

///|
/// Return the currently active owner id (`NONE`, `UNOWNED`, `DISPOSED`, or node id).
#inline
pub fn Topology::owner(self : Topology) -> Int32 {
  self.owner
}

///|
/// Replace the current owner id and return the previous one.
pub fn Topology::set_owner(self : Topology, owner : Int32) -> Int32 {
  let previous = self.owner
  self.owner = owner
  previous
}

///|
/// Enter `owner` as the active owner and return a generation-checked `SavedOwner`.
#inline
pub fn Topology::enter_owner(self : Topology, owner : Int32) -> SavedOwner {
  let previous = self.owner
  self.owner = owner
  {
    id: previous,
    generation: if is_node(previous) {
      self.nodes[previous].generation
    } else {
      0
    },
  }
}

///|
/// Restore the owner saved by `enter_owner` (`DISPOSED` if it was disposed meanwhile).
#inline
pub fn Topology::leave_owner(self : Topology, saved : SavedOwner) -> Unit {
  self.owner = if is_node(saved.id) {
    let n = self.nodes[saved.id]
    if n.generation == saved.generation && !n.is_disposed() {
      saved.id
    } else {
      DISPOSED
    }
  } else {
    saved.id
  }
}

///|
/// Return the currently tracking listener computation id (or `NONE`).
#inline
pub fn Topology::listener(self : Topology) -> Int32 {
  self.listener
}

///|
/// Replace the current listener id and return the previous one.
#inline
pub fn Topology::set_listener(self : Topology, listener : Int32) -> Int32 {
  let previous = self.listener
  self.listener = listener
  previous
}

///|
/// Return whether a live owner currently owns newly allocated nodes.
pub fn Topology::has_owner(self : Topology) -> Bool {
  self.is_live_owner(self.owner)
}

///|
/// Attach or clear a release callback invoked once when node `id` is disposed
/// or released. If `id` is not live and `on_release` is `Some(f)`, runs `f` immediately.
pub fn Topology::set_on_release(
  self : Topology,
  id : Int32,
  on_release : (() -> Unit)?,
) -> Unit {
  if self.is_live_owner(id) {
    self.nodes[id].on_release = on_release
  } else {
    match on_release {
      Some(f) => f()
      None => ()
    }
  }
}

///|
/// Return whether node `id` is a live (non-disposed) owner.
#inline
pub fn Topology::is_live_owner(self : Topology, id : Int32) -> Bool {
  is_node(id) && id < self.nodes.length() && !self.nodes[id].is_disposed()
}

///|
/// Register cleanup callback `f` on the current owner. Runs immediately under
/// `DISPOSED`; returns `false` when no live owner is active.
#owned(f)
pub fn Topology::on_cleanup(self : Topology, f : () -> Unit) -> Bool {
  if self.owner == DISPOSED {
    f()
    return false
  }
  if !self.is_live_owner(self.owner) {
    return false
  }
  self.nodes[self.owner].push_cleanup(f)
  true
}

///|
/// Return whether an update batch/round is currently in progress.
pub fn Topology::in_round(self : Topology) -> Bool {
  self.updates is Some(_)
}

///|
/// Return whether effects are currently being collected in an active round.
pub fn Topology::collecting_effects(self : Topology) -> Bool {
  self.effects is Some(_)
}

///|
/// Drain and return all computation errors captured since the last call, oldest first.
pub fn Topology::take_failures(self : Topology) -> Array[(Int32, Error)] {
  let out = self.failures.copy()
  self.failures.clear()
  out
}

///|
/// Return the number of currently buffered computation failures.
pub fn Topology::failure_count(self : Topology) -> Int32 {
  self.failures.length()
}

///|
/// Clear all buffered computation failures.
pub fn Topology::clear_failures(self : Topology) -> Unit {
  self.failures.clear()
}

///|
/// Return whether a flush exceeded `MAX_RUNS` since the last check, resetting the flag.
pub fn Topology::take_runaway(self : Topology) -> Bool {
  let r = self.runaway
  self.runaway = false
  r
}

///|
fn Topology::queue_effect(self : Topology, id : Int32) -> Unit {
  self.nodes[id].queued_at = self.exec
  let entry : NodeEntry = { id, gen: self.nodes[id].generation, }
  match self.effects {
    Some(q) => q.push(entry)
    None => {
      let q = self.take_queue()
      q.push(entry)
      self.effects = Some(q)
    }
  }
}

///|
fn Topology::queue_update(self : Topology, id : Int32) -> Unit {
  self.nodes[id].queued_at = self.exec
  let entry : NodeEntry = { id, gen: self.nodes[id].generation, }
  match self.updates {
    Some(q) => q.push(entry)
    None => {
      let q = self.take_queue()
      q.push(entry)
      self.updates = Some(q)
    }
  }
}
