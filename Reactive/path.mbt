/// - **Overlay**: higher-order — Per-path reactive subscription tree (`PathStore` / `PathNode`) for fine-grained field, index, key, and length tracking.

///|
/// One navigation step from a parent `PathNode` to a child `PathNode`.
#derive(Eq, Hash, Debug)
pub(all) enum PathStep {
  Field(String)
  Index(Int32)
  Key(String)
  Len
}

///|
/// Structural value representation used by `PathStore::commit` to diff active
/// `PathNode` subscriptions (`Field | Index | Key | Len`) without runtime proxies.
#derive(Eq, Debug)
pub(all) enum PathVal {
  Null
  Bool(Bool)
  Int(Int32)
  Number(Double)
  Str(String)
  Array(Array[PathVal])
  Struct(Map[String, PathVal])
}

///|
/// Construct a `PathVal::Struct` from an `ArrayView` of `(key, value)` pairs.
pub fn PathVal::object(entries : ArrayView[(String, PathVal)]) -> PathVal {
  let m : Map[String, PathVal] = Map([])
  for entry in entries {
    m[entry.0] = entry.1
  }
  Struct(m)
}

///|
fn path_child_val(val : PathVal?, step : PathStep) -> PathVal? {
  match (val, step) {
    (None, _) => None
    (Some(Struct(m)), Field(name)) => m.get(name)
    (Some(Struct(m)), Key(k)) => m.get(k)
    (Some(Array(xs)), Index(i)) =>
      if i >= 0 && i < xs.length() {
        Some(xs[i])
      } else {
        None
      }
    (Some(Array(xs)), Len) => Some(Int(xs.length()))
    (Some(Struct(m)), Len) => Some(Int(m.length()))
    _ => None
  }
}

///|
/// One node in a `PathStore` tree, holding a lazy signal handle on `Graph`
/// and child `PathNode`s partitioned by `Field`, `Index`, `Key`, and `Len`.
pub struct PathNode {
  priv graph : Graph
  priv signal_id : Int32
  priv step : PathStep?
  priv mut version : Int32
  priv fields : Map[String, PathNode]
  priv indices : Map[Int32, PathNode]
  priv keys : Map[String, PathNode]
  priv mut len : PathNode?
  priv mut disposed : Bool
}

///|
fn PathNode::new(graph : Graph, step : PathStep?) -> PathNode {
  {
    graph,
    signal_id: graph.topo.signal_node(),
    step,
    version: 0,
    fields: Map([]),
    indices: Map([]),
    keys: Map([]),
    len: None,
    disposed: false,
  }
}

///|
/// Return the underlying topology signal node id for this path.
pub fn PathNode::signal_id(self : PathNode) -> Int32 {
  self.signal_id
}

///|
/// Return the step that reached this node from its parent (`None` for root).
pub fn PathNode::step(self : PathNode) -> PathStep? {
  self.step
}

///|
/// Return the monotonic version bumped whenever this path is notified.
pub fn PathNode::version(self : PathNode) -> Int32 {
  self.version
}

///|
/// Return the number of direct child `PathNode`s under this node.
pub fn PathNode::child_count(self : PathNode) -> Int32 {
  self.fields.length() +
  self.indices.length() +
  self.keys.length() +
  (if self.len is Some(_) { 1 } else { 0 })
}

///|
/// Find an existing child `PathNode` for `step`, if any.
pub fn PathNode::get_child(self : PathNode, step : PathStep) -> PathNode? {
  match step {
    Field(name) => self.fields.get(name)
    Index(idx) => self.indices.get(idx)
    Key(k) => self.keys.get(k)
    Len => self.len
  }
}

///|
/// Find or lazily allocate the child `PathNode` for `step`.
pub fn PathNode::child(self : PathNode, step : PathStep) -> PathNode {
  match self.get_child(step) {
    Some(existing) => existing
    None => {
      let node = PathNode::new(self.graph, Some(step))
      match step {
        Field(name) => self.fields[name] = node
        Index(idx) => self.indices[idx] = node
        Key(k) => self.keys[k] = node
        Len => self.len = Some(node)
      }
      node
    }
  }
}

///|
/// Subscribe the currently running computation to this `PathNode`.
pub fn PathNode::track(self : PathNode) -> Unit {
  if !self.disposed {
    self.graph.check_read_guard(self.signal_id, "PathNode::track")
    self.graph.topo.read(self.signal_id)
  }
}

///|
/// Bump this node's version and notify its observers.
pub fn PathNode::notify(self : PathNode) -> Unit {
  if self.disposed {
    return
  }
  self.version = @ReactiveKernel.version_bump(self.version)
  if self.graph.topo.observer_count(self.signal_id) > 0 {
    self.graph.topo.notify(self.signal_id)
    self.graph.topo.trigger_schedule()
  }
}

///|
fn PathNode::for_each_child(self : PathNode, f : (PathNode) -> Unit) -> Unit {
  for _, c in self.fields {
    f(c)
  }
  for _, c in self.indices {
    f(c)
  }
  for _, c in self.keys {
    f(c)
  }
  match self.len {
    Some(c) => f(c)
    None => ()
  }
}

///|
fn PathNode::notify_subtree(self : PathNode) -> Unit {
  self.notify()
  self.for_each_child(c => c.notify_subtree())
}

///|
fn path_val_same_opt(a : PathVal?, b : PathVal?) -> Bool {
  match (a, b) {
    (None, None) => true
    (Some(x), Some(y)) => physical_equal(x, y) || x == y
    _ => false
  }
}

///|
fn PathNode::diff_children_unchecked(
  self : PathNode,
  old : PathVal?,
  now : PathVal?,
) -> Bool {
  if self.child_count() == 0 {
    return false
  }
  let mut any_changed = false
  self.for_each_child(c => {
    match c.step {
      None => ()
      Some(step) => {
        let ov = path_child_val(old, step)
        let nv = path_child_val(now, step)
        match (ov, nv) {
          (None, None) => ()
          (Some(x), Some(y)) if physical_equal(x, y) => ()
          _ =>
            if self.graph.topo.observer_count(c.signal_id) == 0 &&
              c.child_count() > 0 {
              if c.diff_children_unchecked(ov, nv) {
                any_changed = true
                c.version = @ReactiveKernel.version_bump(c.version)
              }
            } else if !path_val_same_opt(ov, nv) {
              any_changed = true
              c.notify()
              if c.child_count() > 0 {
                ignore(c.diff_children_unchecked(ov, nv))
              }
            }
        }
      }
    }
  })
  any_changed
}

///|
fn PathNode::count_descendants(self : PathNode) -> Int32 {
  let mut total = 0
  self.for_each_child(c => total += 1 + c.count_descendants())
  total
}

///|
fn PathNode::prune_children(self : PathNode) -> Int32 {
  let mut pruned = 0
  let dead_fields : Array[String] = []
  for name, c in self.fields {
    pruned += c.prune_children()
    if c.child_count() == 0 && self.graph.topo.observer_count(c.signal_id) == 0 {
      dead_fields.push(name)
    }
  }
  for name in dead_fields {
    match self.fields.get(name) {
      Some(c) => {
        c.dispose_self()
        self.fields.remove(name)
        pruned += 1
      }
      None => ()
    }
  }
  let dead_indices : Array[Int32] = []
  for idx, c in self.indices {
    pruned += c.prune_children()
    if c.child_count() == 0 && self.graph.topo.observer_count(c.signal_id) == 0 {
      dead_indices.push(idx)
    }
  }
  for idx in dead_indices {
    match self.indices.get(idx) {
      Some(c) => {
        c.dispose_self()
        self.indices.remove(idx)
        pruned += 1
      }
      None => ()
    }
  }
  let dead_keys : Array[String] = []
  for k, c in self.keys {
    pruned += c.prune_children()
    if c.child_count() == 0 && self.graph.topo.observer_count(c.signal_id) == 0 {
      dead_keys.push(k)
    }
  }
  for k in dead_keys {
    match self.keys.get(k) {
      Some(c) => {
        c.dispose_self()
        self.keys.remove(k)
        pruned += 1
      }
      None => ()
    }
  }
  match self.len {
    Some(c) => {
      pruned += c.prune_children()
      if c.child_count() == 0 &&
        self.graph.topo.observer_count(c.signal_id) == 0 {
        c.dispose_self()
        self.len = None
        pruned += 1
      }
    }
    None => ()
  }
  pruned
}

///|
fn PathNode::dispose_self(self : PathNode) -> Unit {
  if !self.disposed {
    self.disposed = true
    self.graph.topo.drop_handle(self.signal_id)
  }
}

///|
fn PathNode::dispose_all(self : PathNode) -> Unit {
  self.for_each_child(c => c.dispose_all())
  self.fields.clear()
  self.indices.clear()
  self.keys.clear()
  self.len = None
  self.dispose_self()
}

///|
/// Per-field signal store rooted on a `Graph`.
pub struct PathStore {
  priv graph : Graph
  priv root : PathNode
}

///|
/// Create an empty `PathStore` backed by `graph`.
pub fn PathStore::new(graph : Graph) -> PathStore {
  { graph, root: PathNode::new(graph, None), }
}

///|
/// Return the root `PathNode` of this store.
pub fn PathStore::root(self : PathStore) -> PathNode {
  self.root
}

///|
/// Return the existing `PathNode` at `path`, if any computation created it.
pub fn PathStore::find(
  self : PathStore,
  path : ArrayView[PathStep],
) -> PathNode? {
  let mut at = self.root
  for step in path {
    match at.get_child(step) {
      Some(next) => at = next
      None => return None
    }
  }
  Some(at)
}

///|
/// Find or lazily create the `PathNode` at `path`.
pub fn PathStore::node(
  self : PathStore,
  path : ArrayView[PathStep],
) -> PathNode {
  let mut at = self.root
  for step in path {
    at = at.child(step)
  }
  at
}

///|
/// Subscribe the currently running computation to `path`.
pub fn PathStore::track(self : PathStore, path : ArrayView[PathStep]) -> Unit {
  self.node(path).track()
}

///|
/// Track `path` in the active observer and invoke `read`.
pub fn[T] PathStore::read_at(
  self : PathStore,
  path : ArrayView[PathStep],
  read : () -> T,
) -> T {
  self.track(path)
  read()
}

///|
/// Notify observers subscribed at `path` (if that `PathNode` exists),
/// optionally cascading down existing child paths when `subtree` is `true`.
pub fn PathStore::notify(
  self : PathStore,
  path : ArrayView[PathStep],
  subtree~ : Bool = false,
) -> Unit {
  match self.find(path) {
    None => ()
    Some(n) =>
      self.graph.batch(() => {
        if subtree {
          n.notify_subtree()
        } else {
          n.notify()
        }
      })
  }
}

///|
/// Compare `old` vs `now` across active `PathNode`s only and notify every
/// subscribed path whose value changed in a single batch.
pub fn PathStore::commit(
  self : PathStore,
  old : PathVal,
  now : PathVal,
) -> Unit {
  if physical_equal(old, now) {
    return
  }
  if self.graph.topo.observer_count(self.root.signal_id) == 0 &&
    self.root.child_count() > 0 {
    self.graph.batch(() => {
      if self.root.diff_children_unchecked(Some(old), Some(now)) {
        self.root.version = @ReactiveKernel.version_bump(self.root.version)
      }
    })
    return
  }
  if old == now {
    return
  }
  self.graph.batch(() => {
    self.root.notify()
    ignore(self.root.diff_children_unchecked(Some(old), Some(now)))
  })
}

///|
/// Return the number of active `PathNode`s below the root.
pub fn PathStore::node_count(self : PathStore) -> Int32 {
  self.root.count_descendants()
}

///|
/// Remove unwatched leaf/branch `PathNode`s and release their topology signal
/// handles. Returns the number of pruned nodes.
pub fn PathStore::prune(self : PathStore) -> Int32 {
  self.root.prune_children()
}

///|
/// Dispose all `PathNode`s and release every topology signal handle.
pub fn PathStore::dispose(self : PathStore) -> Unit {
  self.root.dispose_all()
}
