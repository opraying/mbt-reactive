/// - **Overlay**: higher-order — O(1) exact-invalidation `SelectorIndex[K]` for keyed selection state (notifies at most 2 key buckets on selection switch: old key + new key).

///|
priv struct SelectorBucket {
  node_id : Int32
  mut refs : Int32
}

///|
/// O(1) keyed selection index.
///
/// Unlike a plain `Signal[K]` (which broadcasts to all N subscribers on every
/// write, or runs N projection predicates with `Signal::select`), `SelectorIndex[K]`
/// routes each `is_selected(key)` observer into a per-key bucket. Switching the
/// selected key from `old_key` to `new_key` notifies ONLY the bucket for
/// `old_key` and the bucket for `new_key` (at most 2 key buckets), doing O(1)
/// work regardless of how many rows exist.
pub struct SelectorIndex[K] {
  priv graph : Graph
  priv mut current : K
  priv value_node : Int32
  priv buckets : Map[K, SelectorBucket]
  priv mut disposed : Bool
  priv mut cleanup : (() -> Unit)?
}

///|
/// Create a standalone unowned `SelectorIndex[K]` on `Graph::default_graph()`.
pub fn[K : Eq + Hash] SelectorIndex::new(initial : K) -> SelectorIndex[K] {
  let g = Graph::default_graph()
  g.unowned(() => g.selector_index(initial))
}

///|
/// Create a `SelectorIndex[K]` on `self`, automatically disposed when the
/// enclosing owner (if any) is disposed.
pub fn[K : Eq + Hash] Graph::selector_index(
  self : Graph,
  initial : K,
) -> SelectorIndex[K] {
  let value_node = self.topo.signal_node()
  let idx : SelectorIndex[K] = {
    graph: self,
    current: initial,
    value_node,
    buckets: Map([]),
    disposed: false,
    cleanup: None,
  }
  if self.has_owner() {
    self.on_cleanup(() => idx.dispose())
  }
  idx
}

///|
/// Create a `SelectorIndex[K]` synchronized with an existing `Signal[K]`.
/// Writes to the source signal propagate into the index with O(1) per-key invalidation.
pub fn[K : Eq + Hash] Signal::selector_index(
  self : Signal[K],
) -> SelectorIndex[K] {
  let idx = self.graph.selector_index(self.peek())
  let unsub = self.subscribe(next => ignore(idx.set(next)))
  idx.cleanup = Some(unsub)
  idx
}

///|
/// Create a `SelectorIndex[K]` synchronized with any `ReadSignal[K]` on `self`.
pub fn[K : Eq + Hash] Graph::selector_index_of(
  self : Graph,
  source : ReadSignal[K],
) -> SelectorIndex[K] {
  let idx = self.selector_index(source.peek())
  let eff = self.render_effect(() => ignore(idx.set(source.get())))
  idx.cleanup = Some(() => eff.dispose())
  idx
}

///|
/// Return whether this selector index is still live (not disposed).
pub fn[K] SelectorIndex::is_live(self : SelectorIndex[K]) -> Bool {
  !self.disposed
}

///|
/// Return the number of currently active subscribed key buckets.
pub fn[K] SelectorIndex::bucket_count(self : SelectorIndex[K]) -> Int32 {
  self.buckets.length()
}

///|
/// Read the currently selected key without tracking a dependency.
pub fn[K] SelectorIndex::peek(self : SelectorIndex[K]) -> K {
  self.current
}

///|
/// Read the currently selected key and track changes to the selected key.
/// Prefer `is_selected(key)` inside list rows for O(1) invalidation.
pub fn[K] SelectorIndex::get(self : SelectorIndex[K]) -> K {
  if self.disposed {
    abort("selector index read after disposal")
  }
  self.graph.check_read_guard(self.value_node, "SelectorIndex::get")
  self.graph.topo.read(self.value_node)
  self.current
}

///|
/// Check whether `key` is currently selected without tracking a dependency.
pub fn[K : Eq] SelectorIndex::peek_selected(
  self : SelectorIndex[K],
  key : K,
) -> Bool {
  self.current == key
}

///|
/// Check whether `key` is currently selected, subscribing the active reactive
/// observer ONLY to `key`'s dedicated bucket.
///
/// Switching selection from `old_key` to `new_key` wakes ONLY observers of
/// `old_key` and `new_key` (never scanning or waking other keys). When the
/// observer re-runs or its owner disposes, the bucket reference is released
/// automatically to prevent leaks.
pub fn[K : Eq + Hash] SelectorIndex::is_selected(
  self : SelectorIndex[K],
  key : K,
) -> Bool {
  if self.disposed {
    return self.current == key
  }
  let topo = self.graph.topo
  if topo.listener() >= 0 {
    let bucket = match self.buckets.get(key) {
      Some(b) => b
      None => {
        let b : SelectorBucket = { node_id: topo.signal_node(), refs: 0, }
        self.buckets[key] = b
        b
      }
    }
    topo.read(bucket.node_id)
    if self.graph.has_owner() {
      bucket.refs += 1
      let expected_node = bucket.node_id
      self.graph.on_cleanup(() => {
        if self.disposed {
          return
        }
        match self.buckets.get(key) {
          Some(cur) if cur.node_id == expected_node => {
            cur.refs -= 1
            if cur.refs <= 0 {
              self.buckets.remove(key)
              self.graph.topo.drop_handle(expected_node)
            }
          }
          _ => ()
        }
      })
    }
  } else {
    self.graph.check_read_guard(self.value_node, "SelectorIndex::is_selected")
  }
  self.current == key
}

///|
/// Switch the selected key to `next`. Returns `true` if the key changed.
/// Notifies at most 2 key buckets (`old_key` and `new_key`) inside a single
/// glitch-free batch.
pub fn[K : Eq + Hash] SelectorIndex::set(
  self : SelectorIndex[K],
  next : K,
) -> Bool {
  if self.disposed || self.current == next {
    return false
  }
  let prev = self.current
  self.current = next
  let topo = self.graph.topo
  self.graph.batch(() => {
    match self.buckets.get(prev) {
      Some(b) => topo.notify(b.node_id)
      None => ()
    }
    match self.buckets.get(next) {
      Some(b) => topo.notify(b.node_id)
      None => ()
    }
    if topo.observer_count(self.value_node) > 0 {
      topo.notify(self.value_node)
    }
  })
  topo.trigger_schedule()
  true
}

///|
/// Transform the selected key in place with `f(current)`; returns whether it changed.
#locals(f)
pub fn[K : Eq + Hash] SelectorIndex::update(
  self : SelectorIndex[K],
  f : (K) -> K,
) -> Bool {
  self.set(f(self.current))
}

///|
/// Dispose this selector index, releasing all key buckets and any source subscription.
pub fn[K] SelectorIndex::dispose(self : SelectorIndex[K]) -> Unit {
  if self.disposed {
    return
  }
  self.disposed = true
  match self.cleanup {
    Some(cb) => {
      self.cleanup = None
      cb()
    }
    None => ()
  }
  let topo = self.graph.topo
  let nodes : Array[Int32] = []
  self.buckets.each((_, b) => nodes.push(b.node_id))
  self.buckets.clear()
  for node_id in nodes {
    topo.drop_handle(node_id)
  }
  topo.drop_handle(self.value_node)
}
