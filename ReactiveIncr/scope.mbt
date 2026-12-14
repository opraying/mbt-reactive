/// - **Overlay**: raii-async — Owner-scoped incremental evaluation context (`Scope`), articulations (`Art`), `MemoTable`, and `CellTable` backed by `@Reactive.Graph`.

///|
let next_art_id : Ref[Int64] = Ref(1L)

///|
fn alloc_art_id() -> Int64 {
  let id = next_art_id.val
  next_art_id.val += 1L
  id
}

///|
/// Owner-scoped incremental evaluation context sharing a `@Reactive.Graph`.
/// Automatically disposes all owned memo tables, cell tables, and nodes when
/// its enclosing reactive owner or `Scope::dispose` runs.
pub struct Scope {
  priv graph : @Reactive.Graph
  priv owner : @Reactive.Owner
  priv naive : Bool
  priv mut path : Name
  priv mut disposed : Bool
  priv mut releases : Array[() -> Unit]
}

///|
/// Create a new `Scope` bound to `graph`. When `graph` has an active owner,
/// disposing that owner automatically disposes this scope.
pub fn Scope::new(graph : @Reactive.Graph, naive~ : Bool = false) -> Scope {
  graph.with_owner(owner => {
    let scope : Scope = {
      graph,
      owner,
      naive,
      path: Unit,
      disposed: false,
      releases: [],
    }
    graph.on_cleanup(() => scope.release_tables())
    scope
  })
}

///|
/// Create a standalone `Scope` backed by a fresh `@Reactive.Graph`.
pub fn Scope::standalone(naive~ : Bool = false) -> Scope {
  Scope::new(@Reactive.Graph::new(), naive~)
}

///|
/// Return the underlying `@Reactive.Graph` shared with UI effects and signals.
pub fn Scope::graph(self : Scope) -> @Reactive.Graph {
  self.graph
}

///|
/// Return the underlying `@Reactive.Owner` controlling this scope's lifetime.
pub fn Scope::owner(self : Scope) -> @Reactive.Owner {
  self.owner
}

///|
/// Return cumulative runtime telemetry of the underlying reactive graph.
pub fn Scope::stats(self : Scope) -> @Reactive.Stats {
  self.graph.stats()
}

///|
/// Return whether this scope runs in uncached naive oracle mode.
pub fn Scope::is_naive(self : Scope) -> Bool {
  self.naive
}

///|
/// Return whether this scope has been disposed.
pub fn Scope::is_disposed(self : Scope) -> Bool {
  self.disposed || !self.owner.is_live()
}

///|
fn Scope::check_live(self : Scope) -> Unit {
  guard !self.is_disposed() else {
    abort("incremental scope has been disposed")
  }
}

///|
fn Scope::release_tables(self : Scope) -> Unit {
  if !self.disposed {
    self.disposed = true
    let releases = self.releases
    self.releases = []
    for r in releases {
      r()
    }
  }
}

///|
/// Release all memo tables, cell tables, and reactive graph nodes owned by this
/// scope, recycling their arena slots immediately. Idempotent.
pub fn Scope::dispose(self : Scope) -> Unit {
  if !self.disposed {
    self.release_tables()
    self.owner.dispose()
  }
}

///|
/// Run `body` inside a nested namespace. Lazy thunks capture their allocation
/// namespace and restore it when demanded.
#locals(body)
pub fn[T] Scope::ns(
  self : Scope,
  name : Name,
  body : () -> T raise?,
) -> T raise? {
  self.check_live()
  let prev = self.path
  self.path = match prev {
    Unit => name
    _ => Pair(prev, name)
  }
  defer {
    self.path = prev
  }
  body()
}

///|
#locals(body)
fn[T] Scope::with_path(self : Scope, path : Name, body : () -> T) -> T {
  let prev = self.path
  self.path = path
  defer {
    self.path = prev
  }
  body()
}

///|
priv enum ArtKind[T] {
  Constant(T)
  Cell(@Reactive.Signal[T])
  Thunk(@Reactive.LazyMemo[T])
  NaiveThunk(() -> T)
}

///|
/// Typed incremental articulation: immutable constant, mutable cell, or lazy
/// cached thunk backed by `@Reactive.Graph`. `Eq` and `Hash` compare O(1)
/// structural identity without forcing contents.
pub struct Art[T] {
  priv id : Int64
  priv scope : Scope
  priv kind : ArtKind[T]
}

///|
pub impl[T] Eq for Art[T] with fn equal(self, other) {
  self.id == other.id
}

///|
pub impl[T] Hash for Art[T] with fn hash_combine(self, hasher) {
  hasher.combine(self.id)
}

///|
pub impl[T] Debug for Art[T] with fn to_repr(self) {
  Debug::to_repr(self.id)
}

///|
pub extend Art with Eq::{equal, not_equal}

///|
pub extend Art with Hash::{hash, hash_combine}

///|
pub extend Art with Debug::{to_repr}

///|
/// Create an immutable articulation (allocates zero reactive graph nodes).
#owned(value)
pub fn[T] Scope::put(self : Scope, value : T) -> Art[T] {
  self.check_live()
  { id: alloc_art_id(), scope: self, kind: Constant(value), }
}

///|
/// Create a mutable incremental cell backed by an owned `@Reactive.Signal[T]`.
pub fn[T : Eq] Scope::cell(self : Scope, value : T) -> Art[T] {
  self.check_live()
  let sig = self.graph.run_with_owner(self.owner, () => self.graph.signal(value))
  { id: alloc_art_id(), scope: self, kind: Cell(sig), }
}

///|
/// Create a demand-driven lazy computation backed by `@Reactive.LazyMemo[T]`.
pub fn[T : Eq] Scope::thunk(self : Scope, compute : () -> T) -> Art[T] {
  self.check_live()
  let captured_path = self.path
  if self.naive {
    let f = () => self.with_path(captured_path, compute)
    return { id: alloc_art_id(), scope: self, kind: NaiveThunk(f), }
  }
  let memo = self.graph.run_with_owner(self.owner, () => {
    self.graph.lazy_memo(() => self.with_path(captured_path, compute))
  })
  { id: alloc_art_id(), scope: self, kind: Thunk(memo), }
}

///|
/// Update a mutable cell and notify dependent reactive observers.
/// Aborts for constants or thunks.
pub fn[T] Art::set(self : Art[T], value : T) -> Unit {
  self.scope.check_live()
  match self.kind {
    Cell(sig) => ignore(sig.set(value))
    _ => abort("Art::set requires a mutable cell")
  }
}

///|
/// Demand the current value and track a reactive dependency in any enclosing
/// computation or UI effect.
pub fn[T] Art::force(self : Art[T]) -> T {
  self.force_cycle(None)
}

///|
/// Demand the current value, returning `fallback` when encountering a recursive cycle.
pub fn[T] Art::force_cycle(self : Art[T], fallback : T?) -> T {
  self.scope.check_live()
  match self.kind {
    Constant(v) => v
    Cell(sig) => sig.get()
    Thunk(memo) => memo.get_cycle(fallback)
    NaiveThunk(f) => f()
  }
}

///|
/// Observe a pure projection `project(value)` without allocating an extra graph node.
pub fn[T, U : Eq] Art::force_map(self : Art[T], project : (T) -> U) -> U {
  self.scope.check_live()
  match self.kind {
    Constant(v) => self.scope.graph.untrack(() => project(v))
    Cell(sig) => sig.select(project)
    Thunk(memo) => memo.select(project)
    NaiveThunk(f) => {
      let v = f()
      self.scope.graph.untrack(() => project(v))
    }
  }
}

///|
/// Create a cached derived articulation in the same scope.
pub fn[T, U : Eq] Art::map(self : Art[T], f : (T) -> U) -> Art[U] {
  self.scope.thunk(() => f(self.force()))
}

///|
/// Return the underlying topology node id if backed by a `Signal` or `LazyMemo`.
pub fn[T] Art::node_id(self : Art[T]) -> Int32? {
  match self.kind {
    Cell(sig) => Some(sig.id())
    Thunk(memo) => Some(memo.id())
    Constant(_) | NaiveThunk(_) => None
  }
}

///|
#valtype
#derive(Eq, Hash)
priv struct NsName {
  ns : Name
  name : Name
}

///|
priv struct NamedEntry[A, T] {
  arg_sig : @Reactive.Signal[A]
  art : Art[T]
}

///|
/// Typed family of nominal & structural memoized computations bound to a `Scope`,
/// supporting bounded-memory eviction of unobserved entries via `sweep_unobserved`
/// and `max_entries`.
pub struct MemoTable[A, T] {
  priv scope : Scope
  priv mut body : ((A) -> T)?
  priv max_entries : Int32?
  priv mut root_named : Map[Name, NamedEntry[A, T]]
  priv mut ns_named : Map[NsName, NamedEntry[A, T]]
  priv mut root_structural : Map[A, Art[T]]
  priv mut structural : Map[(Name, A), Art[T]]
  priv mut sweep_struct : (() -> Int32)?
}

///|
/// Create a memo table bound to `scope`. When `max_entries` is set, unobserved
/// entries are automatically swept once the table reaches the cap.
pub fn[A, T] MemoTable::new(
  scope : Scope,
  body : (A) -> T,
  max_entries? : Int32,
) -> MemoTable[A, T] {
  scope.check_live()
  let table : MemoTable[A, T] = {
    scope,
    body: Some(body),
    max_entries,
    root_named: Default::default(),
    ns_named: Default::default(),
    root_structural: Default::default(),
    structural: Default::default(),
    sweep_struct: None,
  }
  scope.releases.push(() => {
    table.body = None
    table.root_named = Default::default()
    table.ns_named = Default::default()
    table.root_structural = Default::default()
    table.structural = Default::default()
    table.sweep_struct = None
  })
  table
}

///|
/// Create a recursive memo table whose body can invoke itself.
pub fn[A, T] MemoTable::recursive(
  scope : Scope,
  body : (MemoTable[A, T], A) -> T,
  max_entries? : Int32,
) -> MemoTable[A, T] {
  let link : Ref[MemoTable[A, T]?] = Ref(None)
  let table = MemoTable::new(
    scope,
    arg => body(link.val.unwrap(), arg),
    max_entries?,
  )
  link.val = Some(table)
  scope.releases.push(() => link.val = None)
  table
}

///|
/// Return total cached entries currently retained by this table.
pub fn[A, T] MemoTable::len(self : MemoTable[A, T]) -> Int32 {
  self.root_named.length() +
  self.ns_named.length() +
  self.root_structural.length() +
  self.structural.length()
}

///|
/// Sweep entries that currently have zero observers in the reactive topology,
/// disposing their nodes and recycling their arena slots immediately.
pub fn[A, T] MemoTable::sweep_unobserved(self : MemoTable[A, T]) -> Int32 {
  let topo : @ReactiveTopology.Topology = self.scope.graph.topology()
  let mut evicted = 0
  let dead_root : Array[Name] = []
  for name, entry in self.root_named {
    match entry.art.node_id() {
      Some(nid) if !topo.is_running(nid) &&
        topo.has_run(nid) &&
        topo.observer_count(nid) == 0 &&
        topo.observer_count(entry.arg_sig.id()) == 1 => dead_root.push(name)
      _ => ()
    }
  }
  for name in dead_root {
    match self.root_named.get(name) {
      Some(entry) => {
        match entry.art.node_id() {
          Some(nid) => topo.dispose_owner(nid)
          None => ()
        }
        topo.dispose_owner(entry.arg_sig.id())
        self.root_named.remove(name)
        evicted += 1
      }
      None => ()
    }
  }
  let dead_ns : Array[NsName] = []
  for key, entry in self.ns_named {
    match entry.art.node_id() {
      Some(nid) if !topo.is_running(nid) &&
        topo.has_run(nid) &&
        topo.observer_count(nid) == 0 &&
        topo.observer_count(entry.arg_sig.id()) == 1 => dead_ns.push(key)
      _ => ()
    }
  }
  for key in dead_ns {
    match self.ns_named.get(key) {
      Some(entry) => {
        match entry.art.node_id() {
          Some(nid) => topo.dispose_owner(nid)
          None => ()
        }
        topo.dispose_owner(entry.arg_sig.id())
        self.ns_named.remove(key)
        evicted += 1
      }
      None => ()
    }
  }
  match self.sweep_struct {
    Some(f) => evicted += f()
    None => ()
  }
  evicted
}

///|
fn[A, T] MemoTable::maybe_sweep(self : MemoTable[A, T]) -> Unit {
  match self.max_entries {
    Some(limit) if self.len() >= limit => ignore(self.sweep_unobserved())
    _ => ()
  }
}

///|
/// Reuse a stable nominal identity `(namespace, name)`. Updating `arg`
/// invalidates observers of the entry while preserving `Art[T]` identity.
pub fn[A : Eq, T : Eq] MemoTable::named(
  self : MemoTable[A, T],
  name : Name,
  arg : A,
) -> Art[T] {
  let s = self.scope
  s.check_live()
  if s.naive {
    let captured_path = s.path
    let body = self.body.unwrap()
    return {
      id: alloc_art_id(),
      scope: s,
      kind: NaiveThunk(() => s.with_path(captured_path, () => body(arg))),
    }
  }
  let path = s.path
  let existing = match path {
    Unit => self.root_named.get(name)
    _ => self.ns_named.get({ ns: path, name, })
  }
  let entry = match existing {
    Some(e) => {
      if e.arg_sig.peek() != arg {
        ignore(e.arg_sig.set(arg))
      }
      e
    }
    None => {
      self.maybe_sweep()
      let g = s.graph
      let (arg_sig, memo) = g.run_with_owner(s.owner, () => {
        let arg_sig = g.signal(arg)
        let memo = g.lazy_memo(() => {
          let a = arg_sig.get()
          s.with_path(path, () => self.body.unwrap()(a))
        })
        (arg_sig, memo)
      })
      let art : Art[T] = { id: alloc_art_id(), scope: s, kind: Thunk(memo), }
      let e : NamedEntry[A, T] = { arg_sig, art, }
      match path {
        Unit => self.root_named[name] = e
        _ => self.ns_named[{ ns: path, name, }] = e
      }
      e
    }
  }
  if s.graph.topology().listener() >= 0 {
    ignore(entry.arg_sig.select(cur => cur == arg))
  }
  entry.art
}

///|
/// Memoize structurally by `(namespace, arg)`.
pub fn[A : Hash + Eq, T : Eq] MemoTable::structural(
  self : MemoTable[A, T],
  arg : A,
) -> Art[T] {
  let s = self.scope
  s.check_live()
  if s.naive {
    let captured_path = s.path
    let body = self.body.unwrap()
    return {
      id: alloc_art_id(),
      scope: s,
      kind: NaiveThunk(() => s.with_path(captured_path, () => body(arg))),
    }
  }
  let path = s.path
  let existing = match path {
    Unit => self.root_structural.get(arg)
    _ => self.structural.get((path, arg))
  }
  match existing {
    Some(art) => art
    None => {
      if self.sweep_struct is None {
        self.sweep_struct = Some(() => {
          let topo = self.scope.graph.topology()
          let mut n = 0
          let dead_root : Array[A] = []
          for k, art in self.root_structural {
            match art.node_id() {
              Some(nid) if !topo.is_running(nid) &&
                topo.has_run(nid) &&
                topo.observer_count(nid) == 0 => dead_root.push(k)
              _ => ()
            }
          }
          for k in dead_root {
            match self.root_structural.get(k) {
              Some(art) => {
                match art.node_id() {
                  Some(nid) => topo.dispose_owner(nid)
                  None => ()
                }
                self.root_structural.remove(k)
                n += 1
              }
              None => ()
            }
          }
          let dead : Array[(Name, A)] = []
          for k, art in self.structural {
            match art.node_id() {
              Some(nid) if !topo.is_running(nid) &&
                topo.has_run(nid) &&
                topo.observer_count(nid) == 0 => dead.push(k)
              _ => ()
            }
          }
          for k in dead {
            match self.structural.get(k) {
              Some(art) => {
                match art.node_id() {
                  Some(nid) => topo.dispose_owner(nid)
                  None => ()
                }
                self.structural.remove(k)
                n += 1
              }
              None => ()
            }
          }
          n
        })
      }
      self.maybe_sweep()
      let memo = s.graph.run_with_owner(s.owner, () => {
        s.graph.lazy_memo(() => s.with_path(path, () => self.body.unwrap()(arg)))
      })
      let art : Art[T] = { id: alloc_art_id(), scope: s, kind: Thunk(memo), }
      match path {
        Unit => self.root_structural[arg] = art
        _ => self.structural[(path, arg)] = art
      }
      art
    }
  }
}

///|
/// Structurally memoize and immediately demand the computed result.
pub fn[A : Hash + Eq, T : Eq] MemoTable::call(
  self : MemoTable[A, T],
  arg : A,
) -> T {
  self.structural(arg).force()
}

///|
/// Typed family of named mutable cells and hash-consed immutable constants bound to a `Scope`.
pub struct CellTable[T] {
  priv scope : Scope
  priv mut root_named : Map[Name, Art[T]]
  priv mut ns_named : Map[NsName, Art[T]]
  priv mut root_interned : Map[T, Art[T]]
  priv mut interned : Map[(Name, T), Art[T]]
}

///|
/// Create a new `CellTable[T]` bound to `scope`.
pub fn[T] CellTable::new(scope : Scope) -> CellTable[T] {
  scope.check_live()
  let cells : CellTable[T] = {
    scope,
    root_named: Default::default(),
    ns_named: Default::default(),
    root_interned: Default::default(),
    interned: Default::default(),
  }
  scope.releases.push(() => {
    cells.root_named = Default::default()
    cells.ns_named = Default::default()
    cells.root_interned = Default::default()
    cells.interned = Default::default()
  })
  cells
}

///|
/// Allocate or update a named mutable cell in the current namespace.
pub fn[T : Eq] CellTable::cell(
  self : CellTable[T],
  name : Name,
  value : T,
) -> Art[T] {
  let s = self.scope
  s.check_live()
  let path = s.path
  let existing = match path {
    Unit => self.root_named.get(name)
    _ => self.ns_named.get({ ns: path, name, })
  }
  let art = match existing {
    Some(a) => {
      a.set(value)
      a
    }
    None => {
      let a = s.cell(value)
      match path {
        Unit => self.root_named[name] = a
        _ => self.ns_named[{ ns: path, name, }] = a
      }
      a
    }
  }
  if s.graph.topology().listener() >= 0 {
    match art.kind {
      Cell(sig) => ignore(sig.select(cur => cur == value))
      _ => ()
    }
  }
  art
}

///|
/// Hash-cons an immutable value within the current namespace (zero graph nodes allocated).
pub fn[T : Hash + Eq] CellTable::intern(
  self : CellTable[T],
  value : T,
) -> Art[T] {
  let s = self.scope
  s.check_live()
  let path = s.path
  let existing = match path {
    Unit => self.root_interned.get(value)
    _ => self.interned.get((path, value))
  }
  match existing {
    Some(art) => art
    None => {
      let art = s.put(value)
      match path {
        Unit => self.root_interned[value] = art
        _ => self.interned[(path, value)] = art
      }
      art
    }
  }
}
