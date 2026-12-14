/// - **Overlay**: higher-order — Incremental `filter` and `sort_by` list projection (`ProjectedList[T, K]`) with stable `(sort_key, source_index)` total-order binary maintenance and minimal change broadcast.

///|
let next_proj_sub_id : Ref[Int32] = Ref(1)

///|
fn alloc_proj_sub_id() -> Int32 {
  let id = next_proj_sub_id.val
  next_proj_sub_id.val = id + 1
  id
}

///|
/// Single-item or bulk source mutation applied to a `ProjectedList[T, K]`.
#derive(Eq, Debug)
pub(all) enum ListOp[T] {
  Insert(Int32, T)
  Remove(Int32)
  Update(Int32, T)
  Move(Int32, Int32)
  ReplaceAll(Array[T])
}

///|
pub extend ListOp with Eq::{equal, not_equal}

///|
pub extend ListOp with Debug::{to_repr}

///|
/// Minimal projected-output change emitted when a `ListOp[T]` affects the
/// projected view. Operations on filtered-out items that remain filtered-out
/// emit zero changes and trigger zero downstream notifications.
#derive(Eq, Debug)
pub(all) enum ProjectionChange[T] {
  Inserted(Int32, T)
  Removed(Int32)
  Updated(Int32, T)
  Moved(Int32, Int32, T)
  Reset
}

///|
pub extend ProjectionChange with Eq::{equal, not_equal}

///|
pub extend ProjectionChange with Debug::{to_repr}

///|
/// Telemetry counters for verifying incremental maintenance vs full rebuilds.
/// Acyclic: holds only Int64 and Int32 scalar fields.
#unsafe_cycle_free
#derive(Eq, Debug)
pub struct ProjectionStats {
  predicate_evals : Int64
  key_evals : Int64
  rebuild_count : Int64
  incremental_ops : Int64
}

///|
pub extend ProjectionStats with Eq::{equal, not_equal}

///|
pub extend ProjectionStats with Debug::{to_repr}

///|
/// Incrementally maintained filtered and/or sorted list projection.
///
/// Instead of re-filtering and re-sorting all `N` elements on every mutation
/// (O(N log N)), `ProjectedList[T, K]` maintains a sorted index table
/// `positions : Array[Int32]` ordered by:
/// - ascending `source_index` for `filter`-only projections;
/// - lexicographical `(sort_key, source_index)` for `sort_by` / `filter_sort_by`
///   projections (preserving stability and guaranteeing a unique binary-search
///   position for every included element).
///
/// Single-item `Insert`, `Remove`, `Update`, and `Move` operations evaluate the
/// predicate and sort key for ONLY the affected item, locate its exact output
/// slot via binary search, and broadcast minimal `ProjectionChange[T]` deltas.
pub struct ProjectedList[T, K] {
  priv version_sig : @Reactive.Signal[Int32]
  priv source : Array[T]
  priv positions : Array[Int32]
  priv included : Array[Bool]
  priv sort_keys : Array[K?]
  priv mut predicate : ((T) -> Bool)?
  priv mut key_fn : ((T) -> K)?
  priv mut cmp : ((K, K) -> Int32)?
  priv mut is_valid_key : ((K) -> Bool)?
  priv mut last_changes : Array[ProjectionChange[T]]
  priv listeners : Array[(Int32, (ArrayView[ProjectionChange[T]]) -> Unit)]
  priv mut predicate_evals : Int64
  priv mut key_evals : Int64
  priv mut rebuild_count : Int64
  priv mut incremental_ops : Int64
}

///|
fn[T, K] ProjectedList::make_raw(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  predicate : ((T) -> Bool)?,
  key_fn : ((T) -> K)?,
  cmp : ((K, K) -> Int32)?,
  is_valid_key : ((K) -> Bool)?,
) -> ProjectedList[T, K] {
  let version_sig = graph.signal(0)
  let src : Array[T] = Array(capacity=initial.length())
  for item in initial {
    src.push(item)
  }
  let proj : ProjectedList[T, K] = {
    version_sig,
    source: src,
    positions: [],
    included: [],
    sort_keys: [],
    predicate,
    key_fn,
    cmp,
    is_valid_key,
    last_changes: [],
    listeners: [],
    predicate_evals: 0L,
    key_evals: 0L,
    rebuild_count: 0L,
    incremental_ops: 0L,
  }
  ignore(proj.rebuild_internal(notify=false))
  proj
}

///|
/// Create an incrementally maintained `filter` projection on `graph`.
pub fn[T] ProjectedList::filter(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  predicate~ : (T) -> Bool,
) -> ProjectedList[T, Unit] {
  ProjectedList::make_raw(graph, initial, Some(predicate), None, None, None)
}

///|
/// Create an incrementally maintained `sort_by` projection on `graph` using `Compare`.
pub fn[T, K : Compare] ProjectedList::sort_by(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  key~ : (T) -> K,
  is_valid_key? : (K) -> Bool,
) -> ProjectedList[T, K] {
  ProjectedList::make_raw(
    graph,
    initial,
    None,
    Some(key),
    Some((a, b) => a.compare(b)),
    is_valid_key,
  )
}

///|
/// Create an incrementally maintained `sort_by` projection on `graph` with a custom comparator.
pub fn[T, K] ProjectedList::sort_by_with(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  key~ : (T) -> K,
  compare~ : (K, K) -> Int32,
  is_valid_key? : (K) -> Bool,
) -> ProjectedList[T, K] {
  ProjectedList::make_raw(
    graph,
    initial,
    None,
    Some(key),
    Some(compare),
    is_valid_key,
  )
}

///|
/// Create an incrementally maintained combined `filter` + `sort_by` projection on `graph`.
pub fn[T, K : Compare] ProjectedList::filter_sort_by(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  predicate~ : (T) -> Bool,
  key~ : (T) -> K,
  is_valid_key? : (K) -> Bool,
) -> ProjectedList[T, K] {
  ProjectedList::make_raw(
    graph,
    initial,
    Some(predicate),
    Some(key),
    Some((a, b) => a.compare(b)),
    is_valid_key,
  )
}

///|
/// Create an incrementally maintained combined `filter` + `sort_by` projection
/// with a custom comparator.
pub fn[T, K] ProjectedList::filter_sort_by_with(
  graph : @Reactive.Graph,
  initial : ArrayView[T],
  predicate~ : (T) -> Bool,
  key~ : (T) -> K,
  compare~ : (K, K) -> Int32,
  is_valid_key? : (K) -> Bool,
) -> ProjectedList[T, K] {
  ProjectedList::make_raw(
    graph,
    initial,
    Some(predicate),
    Some(key),
    Some(compare),
    is_valid_key,
  )
}

///|
fn[T, K] ProjectedList::eval_predicate(
  self : ProjectedList[T, K],
  item : T,
) -> Bool {
  match self.predicate {
    Some(pred) => {
      self.predicate_evals += 1L
      pred(item)
    }
    None => true
  }
}

///|
#valtype
priv struct EvalKeyResult[K] {
  key : K?
  valid : Bool
}

///|
fn[T, K] ProjectedList::eval_key(
  self : ProjectedList[T, K],
  item : T,
) -> EvalKeyResult[K] {
  match self.key_fn {
    Some(kf) => {
      self.key_evals += 1L
      let k = kf(item)
      let valid = match self.is_valid_key {
        Some(check) => check(k)
        None => true
      }
      { key: Some(k), valid, }
    }
    None => { key: None, valid: true, }
  }
}

///|
fn[T, K] ProjectedList::compare_keys(
  self : ProjectedList[T, K],
  a : K,
  b : K,
) -> Int32 {
  let cmp = self.cmp.unwrap()
  match self.is_valid_key {
    Some(check) => {
      let va = check(a)
      let vb = check(b)
      if va && vb {
        cmp(a, b)
      } else if va {
        -1
      } else if vb {
        1
      } else {
        0
      }
    }
    None => cmp(a, b)
  }
}

///|
/// Compare two included entries by `(sort_key, source_index)`.
fn[T, K] ProjectedList::compare_src_entries(
  self : ProjectedList[T, K],
  src_a : Int32,
  key_a : K?,
  src_b : Int32,
  key_b : K?,
) -> Int32 {
  match (self.cmp, key_a, key_b) {
    (Some(_), Some(ka), Some(kb)) => {
      let c = self.compare_keys(ka, kb)
      if c != 0 {
        c
      } else {
        src_a - src_b
      }
    }
    _ => src_a - src_b
  }
}

///|
/// Binary search `self.positions` for the lower bound of `(target_key, target_src)`.
fn[T, K] ProjectedList::lower_bound(
  self : ProjectedList[T, K],
  target_src : Int32,
  target_key : K?,
) -> Int32 {
  let mut lo = 0
  let mut hi = self.positions.length()
  while lo < hi {
    let mid = @ReactiveKernel.midpoint(lo, hi)
    let p = self.positions[mid]
    let p_key = if self.cmp is Some(_) { self.sort_keys[p] } else { None }
    if self.compare_src_entries(p, p_key, target_src, target_key) < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn[T, K] ProjectedList::emit(
  self : ProjectedList[T, K],
  changes : Array[ProjectionChange[T]],
) -> Array[ProjectionChange[T]] {
  self.last_changes = changes
  if !changes.is_empty() {
    ignore(self.version_sig.update(v => v + 1))
    if !self.listeners.is_empty() {
      let list = self.listeners
      if list.length() == 1 {
        (list[0].1)(changes)
      } else {
        let snapshot = list.copy()
        for entry in snapshot {
          (entry.1)(changes)
        }
      }
    }
  }
  changes
}

///|
fn[T, K] ProjectedList::rebuild_internal(
  self : ProjectedList[T, K],
  notify~ : Bool,
) -> Array[ProjectionChange[T]] {
  self.rebuild_count += 1L
  self.positions.clear()
  self.included.clear()
  self.sort_keys.clear()
  let has_sort = self.cmp is Some(_)
  for i in 0..<self.source.length() {
    let item = self.source[i]
    let inc = self.eval_predicate(item)
    self.included.push(inc)
    if has_sort {
      if inc {
        let res = self.eval_key(item)
        self.sort_keys.push(res.key)
      } else {
        self.sort_keys.push(None)
      }
    }
    if inc {
      self.positions.push(i)
    }
  }
  if has_sort && self.positions.length() > 1 {
    self.positions.sort_by((a, b) => {
      self.compare_src_entries(a, self.sort_keys[a], b, self.sort_keys[b])
    })
  }
  let changes : Array[ProjectionChange[T]] = [Reset]
  if notify {
    self.emit(changes)
  } else {
    self.last_changes = changes
    changes
  }
}

///|
/// Force a full projection rebuild (e.g. when external filter/sort parameters change).
pub fn[T, K] ProjectedList::rebuild(
  self : ProjectedList[T, K],
) -> Array[ProjectionChange[T]] {
  self.rebuild_internal(notify=true)
}

///|
/// Replace the filter predicate and rebuild the projection.
pub fn[T, K] ProjectedList::set_predicate(
  self : ProjectedList[T, K],
  predicate : ((T) -> Bool)?,
) -> Array[ProjectionChange[T]] {
  self.predicate = predicate
  self.rebuild_internal(notify=true)
}

///|
/// Replace the sort key extractor and comparator and rebuild the projection.
pub fn[T, K] ProjectedList::set_sort_by(
  self : ProjectedList[T, K],
  key : (T) -> K,
  compare~ : (K, K) -> Int32,
  is_valid_key? : (K) -> Bool,
) -> Array[ProjectionChange[T]] {
  self.key_fn = Some(key)
  self.cmp = Some(compare)
  self.is_valid_key = is_valid_key
  self.rebuild_internal(notify=true)
}

///|
/// Incrementally insert `item` at source index `index` (clamped to `[0, source_len]`).
#owned(item)
pub fn[T, K] ProjectedList::insert(
  self : ProjectedList[T, K],
  index : Int32,
  item : T,
) -> Array[ProjectionChange[T]] {
  let n = self.source.length()
  let at = if index < 0 { 0 } else if index > n { n } else { index }
  let inc = self.eval_predicate(item)
  let has_sort = self.cmp is Some(_)
  let key_res : EvalKeyResult[K] = if has_sort && inc {
    self.eval_key(item)
  } else {
    { key: None, valid: true, }
  }
  self.source.insert(at, item)
  self.included.insert(at, inc)
  if has_sort {
    self.sort_keys.insert(at, key_res.key)
  }
  if !key_res.valid {
    return self.rebuild_internal(notify=true)
  }
  if at < n {
    for i in 0..<self.positions.length() {
      if self.positions[i] >= at {
        self.positions[i] = self.positions[i] + 1
      }
    }
  }
  self.incremental_ops += 1L
  if !inc {
    return self.emit([])
  }
  if !has_sort && at == n {
    let out_idx = self.positions.length()
    self.positions.push(at)
    return self.emit([Inserted(out_idx, item)])
  }
  let out_idx = self.lower_bound(at, key_res.key)
  self.positions.insert(out_idx, at)
  self.emit([Inserted(out_idx, item)])
}

///|
/// Append `item` to the end of the source list and incrementally maintain the projection.
#owned(item)
pub fn[T, K] ProjectedList::push(
  self : ProjectedList[T, K],
  item : T,
) -> Array[ProjectionChange[T]] {
  self.insert(self.source.length(), item)
}

///|
/// Incrementally remove the item at source index `index`.
pub fn[T, K] ProjectedList::remove(
  self : ProjectedList[T, K],
  index : Int32,
) -> Array[ProjectionChange[T]] {
  let n = self.source.length()
  if index < 0 || index >= n {
    return self.emit([])
  }
  let has_sort = self.cmp is Some(_)
  let was_inc = self.included[index]
  let mut removed_out = -1
  if was_inc {
    let old_key = if has_sort { self.sort_keys[index] } else { None }
    let out_idx = self.lower_bound(index, old_key)
    if out_idx < self.positions.length() && self.positions[out_idx] == index {
      ignore(self.positions.remove(out_idx))
      removed_out = out_idx
    } else {
      ignore(self.source.remove(index))
      return self.rebuild_internal(notify=true)
    }
  }
  ignore(self.source.remove(index))
  ignore(self.included.remove(index))
  if has_sort {
    ignore(self.sort_keys.remove(index))
  }
  for i in 0..<self.positions.length() {
    if self.positions[i] > index {
      self.positions[i] = self.positions[i] - 1
    }
  }
  self.incremental_ops += 1L
  if was_inc {
    self.emit([Removed(removed_out)])
  } else {
    self.emit([])
  }
}

///|
/// Incrementally update the item at source index `index`.
#owned(item)
pub fn[T, K] ProjectedList::update(
  self : ProjectedList[T, K],
  index : Int32,
  item : T,
) -> Array[ProjectionChange[T]] {
  let n = self.source.length()
  if index < 0 || index >= n {
    return self.emit([])
  }
  let has_sort = self.cmp is Some(_)
  let was_inc = self.included[index]
  let now_inc = self.eval_predicate(item)
  self.incremental_ops += 1L
  if !was_inc && !now_inc {
    self.source[index] = item
    return self.emit([])
  }
  if !was_inc && now_inc {
    let key_res : EvalKeyResult[K] = if has_sort {
      self.eval_key(item)
    } else {
      { key: None, valid: true, }
    }
    self.source[index] = item
    self.included[index] = true
    if has_sort {
      self.sort_keys[index] = key_res.key
    }
    if !key_res.valid {
      return self.rebuild_internal(notify=true)
    }
    let out_idx = self.lower_bound(index, key_res.key)
    self.positions.insert(out_idx, index)
    return self.emit([Inserted(out_idx, item)])
  }
  if was_inc && !now_inc {
    let old_key = if has_sort { self.sort_keys[index] } else { None }
    let old_out = self.lower_bound(index, old_key)
    if old_out < self.positions.length() && self.positions[old_out] == index {
      ignore(self.positions.remove(old_out))
    } else {
      self.source[index] = item
      return self.rebuild_internal(notify=true)
    }
    self.source[index] = item
    self.included[index] = false
    if has_sort {
      self.sort_keys[index] = None
    }
    return self.emit([Removed(old_out)])
  }
  // was_inc && now_inc
  if !has_sort {
    let out_idx = self.lower_bound(index, None)
    self.source[index] = item
    if out_idx < self.positions.length() && self.positions[out_idx] == index {
      return self.emit([Updated(out_idx, item)])
    }
    return self.rebuild_internal(notify=true)
  }
  let old_key = self.sort_keys[index]
  let key_res = self.eval_key(item)
  let new_key = key_res.key
  if !key_res.valid {
    self.source[index] = item
    return self.rebuild_internal(notify=true)
  }
  let key_unchanged = match (old_key, new_key) {
    (Some(ok), Some(nk)) => self.compare_keys(ok, nk) == 0
    _ => false
  }
  if key_unchanged {
    let out_idx = self.lower_bound(index, old_key)
    self.source[index] = item
    self.sort_keys[index] = new_key
    if out_idx < self.positions.length() && self.positions[out_idx] == index {
      return self.emit([Updated(out_idx, item)])
    }
    return self.rebuild_internal(notify=true)
  }
  let old_out = self.lower_bound(index, old_key)
  if old_out < self.positions.length() && self.positions[old_out] == index {
    ignore(self.positions.remove(old_out))
  } else {
    self.source[index] = item
    return self.rebuild_internal(notify=true)
  }
  self.source[index] = item
  self.sort_keys[index] = new_key
  let new_out = self.lower_bound(index, new_key)
  self.positions.insert(new_out, index)
  if old_out == new_out {
    self.emit([Updated(new_out, item)])
  } else {
    self.emit([Moved(old_out, new_out, item)])
  }
}

///|
/// Incrementally move the source item at `from` to source index `to`.
pub fn[T, K] ProjectedList::move_item(
  self : ProjectedList[T, K],
  from : Int32,
  to : Int32,
) -> Array[ProjectionChange[T]] {
  let n = self.source.length()
  if from < 0 || from >= n || to < 0 || to >= n || from == to {
    return self.emit([])
  }
  let has_sort = self.cmp is Some(_)
  let was_inc = self.included[from]
  let saved_key = if has_sort { self.sort_keys[from] } else { None }
  let mut old_out = -1
  if was_inc {
    let idx = self.lower_bound(from, saved_key)
    if idx < self.positions.length() && self.positions[idx] == from {
      ignore(self.positions.remove(idx))
      old_out = idx
    } else {
      let item = self.source.remove(from)
      self.source.insert(to, item)
      return self.rebuild_internal(notify=true)
    }
  }
  let item = self.source.remove(from)
  let inc = self.included.remove(from)
  self.source.insert(to, item)
  self.included.insert(to, inc)
  if has_sort {
    let k = self.sort_keys.remove(from)
    self.sort_keys.insert(to, k)
  }
  if from < to {
    for i in 0..<self.positions.length() {
      let p = self.positions[i]
      if p > from && p <= to {
        self.positions[i] = p - 1
      }
    }
  } else {
    for i in 0..<self.positions.length() {
      let p = self.positions[i]
      if p >= to && p < from {
        self.positions[i] = p + 1
      }
    }
  }
  self.incremental_ops += 1L
  if !was_inc {
    return self.emit([])
  }
  let new_out = self.lower_bound(to, saved_key)
  self.positions.insert(new_out, to)
  if old_out == new_out {
    self.emit([])
  } else {
    self.emit([Moved(old_out, new_out, item)])
  }
}

///|
/// Replace all source items and rebuild the projection.
pub fn[T, K] ProjectedList::replace_all(
  self : ProjectedList[T, K],
  items : ArrayView[T],
) -> Array[ProjectionChange[T]] {
  self.source.clear()
  for item in items {
    self.source.push(item)
  }
  self.rebuild_internal(notify=true)
}

///|
/// Apply a typed `ListOp[T]` to this projection.
#owned(op)
pub fn[T, K] ProjectedList::apply(
  self : ProjectedList[T, K],
  op : ListOp[T],
) -> Array[ProjectionChange[T]] {
  match op {
    Insert(idx, item) => self.insert(idx, item)
    Remove(idx) => self.remove(idx)
    Update(idx, item) => self.update(idx, item)
    Move(from, to) => self.move_item(from, to)
    ReplaceAll(items) => self.replace_all(items)
  }
}

///|
/// Tracked version counter (increments only when the projected output changes).
pub fn[T, K] ProjectedList::version(self : ProjectedList[T, K]) -> Int32 {
  self.version_sig.get()
}

///|
/// Tracked projected item count.
pub fn[T, K] ProjectedList::len(self : ProjectedList[T, K]) -> Int32 {
  ignore(self.version_sig.get())
  self.positions.length()
}

///|
/// Untracked projected item count.
pub fn[T, K] ProjectedList::peek_len(self : ProjectedList[T, K]) -> Int32 {
  self.positions.length()
}

///|
/// Tracked source item count.
pub fn[T, K] ProjectedList::source_len(self : ProjectedList[T, K]) -> Int32 {
  ignore(self.version_sig.get())
  self.source.length()
}

///|
/// Tracked read of the projected item at `projected_index`.
pub fn[T, K] ProjectedList::get(
  self : ProjectedList[T, K],
  projected_index : Int32,
) -> T? {
  ignore(self.version_sig.get())
  self.peek_get(projected_index)
}

///|
/// Untracked read of the projected item at `projected_index`.
pub fn[T, K] ProjectedList::peek_get(
  self : ProjectedList[T, K],
  projected_index : Int32,
) -> T? {
  if projected_index < 0 || projected_index >= self.positions.length() {
    None
  } else {
    Some(self.source[self.positions[projected_index]])
  }
}

///|
/// Tracked read of the source index corresponding to `projected_index`.
pub fn[T, K] ProjectedList::source_index_at(
  self : ProjectedList[T, K],
  projected_index : Int32,
) -> Int32? {
  ignore(self.version_sig.get())
  if projected_index < 0 || projected_index >= self.positions.length() {
    None
  } else {
    Some(self.positions[projected_index])
  }
}

///|
/// Tracked read of the ordered source-index table.
pub fn[T, K] ProjectedList::positions(
  self : ProjectedList[T, K],
) -> ArrayView[Int32] {
  ignore(self.version_sig.get())
  self.positions
}

///|
/// Tracked materialization of all projected items.
pub fn[T, K] ProjectedList::items(self : ProjectedList[T, K]) -> Array[T] {
  ignore(self.version_sig.get())
  self.peek_items()
}

///|
/// Untracked materialization of all projected items.
pub fn[T, K] ProjectedList::peek_items(self : ProjectedList[T, K]) -> Array[T] {
  let out : Array[T] = Array(capacity=self.positions.length())
  for src_idx in self.positions {
    out.push(self.source[src_idx])
  }
  out
}

///|
/// Tracked materialization of a viewport window `[start, start + count)` without
/// copying elements outside the visible range.
pub fn[T, K] ProjectedList::window(
  self : ProjectedList[T, K],
  start : Int32,
  count : Int32,
) -> Array[T] {
  ignore(self.version_sig.get())
  let n = self.positions.length()
  if count <= 0 || start >= n {
    return []
  }
  let lo = if start < 0 { 0 } else { start }
  let hi = (lo + count).min(n)
  let out : Array[T] = Array(capacity=hi - lo)
  for i in lo..<hi {
    out.push(self.source[self.positions[i]])
  }
  out
}

///|
/// Return the minimal changes emitted by the most recent mutation.
pub fn[T, K] ProjectedList::last_changes(
  self : ProjectedList[T, K],
) -> ArrayView[ProjectionChange[T]] {
  self.last_changes
}

///|
/// Subscribe to minimal `ProjectionChange[T]` batches; returns an idempotent
/// unsubscribe closure.
pub fn[T, K] ProjectedList::subscribe(
  self : ProjectedList[T, K],
  on_changes : (ArrayView[ProjectionChange[T]]) -> Unit,
) -> () -> Unit {
  let sid = alloc_proj_sub_id()
  self.listeners.push((sid, on_changes))
  () => self.listeners.retain(e => e.0 != sid)
}

///|
/// Return incremental vs rebuild telemetry counters.
pub fn[T, K] ProjectedList::stats(
  self : ProjectedList[T, K],
) -> ProjectionStats {
  {
    predicate_evals: self.predicate_evals,
    key_evals: self.key_evals,
    rebuild_count: self.rebuild_count,
    incremental_ops: self.incremental_ops,
  }
}

///|
/// Reset incremental telemetry counters to zero.
pub fn[T, K] ProjectedList::reset_stats(self : ProjectedList[T, K]) -> Unit {
  self.predicate_evals = 0L
  self.key_evals = 0L
  self.rebuild_count = 0L
  self.incremental_ops = 0L
}
