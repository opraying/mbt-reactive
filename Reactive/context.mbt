/// - **Overlay**: raii-async — Tree-scoped typed reactive `Context[T]` with provider-side memoized `Computed[T]` (`Memo[T]`) and automatic `Owner::dispose()` slot cleanup.

///|
/// Memoized derived computation handle (alias of `Memo[T]`), used as the
/// per-provider reactive cell in `Context[T]`.
pub type Computed[T] = Memo[T]

///|
priv enum ContextSlot[T] {
  Empty
  Const(T)
  Dynamic(Memo[T])
}

///|
/// Statically typed tree-scoped reactive context key.
///
/// Providers mount a memoized `Computed[T]` (or zero-node constant slot for
/// `provide_value`) scoped to an `Owner` frame with no global revision signal,
/// so nested overrides never wake sibling subtrees, upstream updates evaluate
/// the provider computation once across any number of consumers (respecting
/// custom `same`), and `Owner::dispose()` frees provider slots automatically.
pub struct Context[T] {
  priv id : Int32
  priv values : Array[ContextSlot[T]]
  priv free_slots : Array[Int32]
  priv mut next_slot : Int32
  priv mut live_count : Int32
  priv default_fn : () -> T
  priv same : ((T, T) -> Bool)?
}

///|
/// Create a new tree-scoped `Context[T]` with lazy `default_fn` fallback and
/// optional custom equality predicate `same` for provider memo pruning.
pub fn[T] Context::new(
  default_fn : () -> T,
  same? : (T, T) -> Bool,
) -> Context[T] {
  {
    id: alloc_context_key_id(),
    values: [],
    free_slots: [],
    next_slot: 1,
    live_count: 0,
    default_fn,
    same,
  }
}

///|
/// Create a new tree-scoped `Context[T]` using `Eq` equality on provider memos.
pub fn[T : Eq] Context::new_eq(default_fn : () -> T) -> Context[T] {
  Context::new(default_fn, same=(a, b) => a == b)
}

///|
/// Return the unique integer identifier of this `Context[T]`.
pub fn[T] Context::id(self : Context[T]) -> Int32 {
  self.id
}

///|
/// Return the number of currently live provider slots bound to this `Context[T]`.
pub fn[T] Context::active_providers(self : Context[T]) -> Int32 {
  self.live_count
}

///|
/// Return the number of released provider slots currently waiting for reuse.
pub fn[T] Context::free_slot_count(self : Context[T]) -> Int32 {
  self.free_slots.length()
}

///|
/// Return the high-water mark of provider slots ever allocated for this `Context[T]`.
pub fn[T] Context::slot_capacity(self : Context[T]) -> Int32 {
  self.next_slot - 1
}

///|
fn[T] Context::alloc_slot(self : Context[T]) -> Int32 {
  match self.free_slots.pop() {
    Some(reused) => reused
    None => {
      let s = self.next_slot
      self.next_slot += 1
      s
    }
  }
}

///|
fn[T] Context::set_slot(
  self : Context[T],
  slot : Int32,
  entry : ContextSlot[T],
) -> Unit {
  let idx = slot - 1
  if idx == self.values.length() {
    self.values.push(entry)
  } else {
    self.values[idx] = entry
  }
}

///|
fn[T] Context::release_slot(
  self : Context[T],
  topo : @ReactiveTopology.Topology,
  slot : Int32,
) -> Unit {
  let idx = slot - 1
  match self.values[idx] {
    Dynamic(m) if topo.live(m.id, m.generation) => topo.dispose(m.id)
    _ => ()
  }
  self.values[idx] = Empty
  self.live_count -= 1
  self.free_slots.push(slot)
}

///|
/// Bind a provider-side memoized `Computed[T]` evaluating `compute` onto the
/// current active `Owner` on `self`.
///
/// Evaluates `compute` once per upstream dependency change, respects `ctx`'s
/// custom `same` predicate, never notifies sibling subtrees, and frees its
/// provider slot and memo automatically on `Owner::dispose()`.
/// Returns `None` when no live `Owner` is active.
pub fn[T] Graph::provide_context_computed(
  self : Graph,
  ctx : Context[T],
  compute : () -> T,
) -> Computed[T]? {
  if !self.topo.has_owner() {
    return None
  }
  let same = match ctx.same {
    Some(eq) => eq
    None => (_, _) => false
  }
  // Create the provider memo before pushing the frame onto the active owner so
  // nested overrides calling `read_context(ctx)` resolve the outer provider.
  let memo = self.memo_with(compute, same~)
  let slot = ctx.alloc_slot()
  ctx.set_slot(slot, Dynamic(memo))
  ctx.live_count += 1
  let ok = self.topo.provide_frame(ctx.id, slot, () => {
    ctx.release_slot(self.topo, slot)
  })
  if !ok {
    ctx.values[slot - 1] = Empty
    ctx.live_count -= 1
    ctx.free_slots.push(slot)
    if self.topo.live(memo.id, memo.generation) {
      self.topo.dispose(memo.id)
    }
    return None
  }
  Some(memo)
}

///|
/// Bind a provider-side memoized `Computed[T]` evaluating `compute` onto the
/// current active `Owner` on `self`. Returns `false` if no live `Owner` is active.
pub fn[T] Graph::provide_context(
  self : Graph,
  ctx : Context[T],
  compute : () -> T,
) -> Bool {
  self.provide_context_computed(ctx, compute) is Some(_)
}

///|
/// Bind a constant `value` for `ctx` on the current active `Owner` on `self`.
/// Returns `false` if no live `Owner` is active.
pub fn[T] Graph::provide_context_value(
  self : Graph,
  ctx : Context[T],
  value : T,
) -> Bool {
  if !self.topo.has_owner() {
    return false
  }
  let slot = ctx.alloc_slot()
  ctx.set_slot(slot, Const(value))
  ctx.live_count += 1
  let ok = self.topo.provide_frame(ctx.id, slot, () => {
    ctx.release_slot(self.topo, slot)
  })
  if !ok {
    ctx.values[slot - 1] = Empty
    ctx.live_count -= 1
    ctx.free_slots.push(slot)
    return false
  }
  true
}

///|
fn[T] Graph::lookup_context_slot(
  self : Graph,
  ctx : Context[T],
) -> ContextSlot[T] {
  match self.topo.lookup_frame(ctx.id) {
    Some(slot) => {
      let idx = slot - 1
      if idx >= 0 && idx < ctx.values.length() {
        ctx.values[idx]
      } else {
        Empty
      }
    }
    None => Empty
  }
}

///|
/// Return the nearest ancestor provider's `Computed[T]` for `ctx` along the
/// current `Owner` chain, or `None` if no provider is mounted.
pub fn[T] Graph::context_computed(
  self : Graph,
  ctx : Context[T],
) -> Computed[T]? {
  match self.topo.lookup_frame(ctx.id) {
    Some(slot) => {
      let idx = slot - 1
      if idx < 0 || idx >= ctx.values.length() {
        return None
      }
      match ctx.values[idx] {
        Dynamic(memo) =>
          if self.topo.live(memo.id, memo.generation) {
            Some(memo)
          } else {
            None
          }
        Const(value) => {
          let same = match ctx.same {
            Some(eq) => eq
            None => (_, _) => false
          }
          let memo = self.unowned(() => self.memo_with(() => value, same~))
          ctx.values[idx] = Dynamic(memo)
          Some(memo)
        }
        Empty => None
      }
    }
    None => None
  }
}

///|
/// Return whether a live provider for `ctx` exists in the current `Owner` chain.
pub fn[T] Graph::has_context(self : Graph, ctx : Context[T]) -> Bool {
  match self.lookup_context_slot(ctx) {
    Const(_) => true
    Dynamic(memo) => self.topo.live(memo.id, memo.generation)
    Empty => false
  }
}

///|
/// Read the current value of `ctx` along the current `Owner` chain, subscribing
/// the active observer to the provider's `Computed[T]` (or calling `default_fn()`
/// when no provider is active).
pub fn[T] Graph::read_context(self : Graph, ctx : Context[T]) -> T {
  match self.lookup_context_slot(ctx) {
    Const(value) => value
    Dynamic(memo) =>
      if self.topo.live(memo.id, memo.generation) {
        memo.get()
      } else {
        (ctx.default_fn)()
      }
    Empty => (ctx.default_fn)()
  }
}

///|
/// Read the current value of `ctx` without tracking a reactive dependency.
pub fn[T] Graph::peek_context(self : Graph, ctx : Context[T]) -> T {
  match self.lookup_context_slot(ctx) {
    Const(value) => value
    Dynamic(memo) =>
      if self.topo.live(memo.id, memo.generation) {
        self.untrack(() => memo.get())
      } else {
        (ctx.default_fn)()
      }
    Empty => (ctx.default_fn)()
  }
}

///|
/// Bind a provider-side memoized `Computed[T]` for `self` on the current `Owner`
/// of `graph` (defaults to `Graph::default_graph()`).
pub fn[T] Context::provide_computed(
  self : Context[T],
  compute : () -> T,
  graph? : Graph,
) -> Computed[T]? {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.provide_context_computed(self, compute)
}

///|
/// Bind a provider-side memoized `Computed[T]` for `self` on the current `Owner`
/// of `graph` (defaults to `Graph::default_graph()`).
pub fn[T] Context::provide(
  self : Context[T],
  compute : () -> T,
  graph? : Graph,
) -> Bool {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.provide_context(self, compute)
}

///|
/// Bind a constant `value` for `self` on the current `Owner` of `graph`
/// (defaults to `Graph::default_graph()`).
pub fn[T] Context::provide_value(
  self : Context[T],
  value : T,
  graph? : Graph,
) -> Bool {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.provide_context_value(self, value)
}

///|
/// Read and track the nearest provider's value for `self` on `graph`
/// (defaults to `Graph::default_graph()`).
pub fn[T] Context::get(self : Context[T], graph? : Graph) -> T {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.read_context(self)
}

///|
/// Read the nearest provider's value for `self` without tracking dependencies.
pub fn[T] Context::peek(self : Context[T], graph? : Graph) -> T {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.peek_context(self)
}

///|
/// Return the nearest ancestor provider's `Computed[T]` for `self` on `graph`.
pub fn[T] Context::computed(self : Context[T], graph? : Graph) -> Computed[T]? {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  g.context_computed(self)
}

///|
/// Return a `ReadSignal[T]` facade bound to the nearest provider of `self`
/// (or `default_fn()` when unprovided).
pub fn[T] Context::as_read(self : Context[T], graph? : Graph) -> ReadSignal[T] {
  let g = graph.unwrap_or_else(() => Graph::default_graph())
  match g.context_computed(self) {
    Some(memo) => memo.as_read()
    None =>
      ReadSignal::from_fn(
        () => g.read_context(self),
        peek=() => g.peek_context(self),
        graph=g,
      )
  }
}
