/// - **Overlay**: raii-async — Zero-overhead-when-disabled `CauseId`, `CausalRing`, `FactKind`, `ConsequenceKind`, and strict untracked-read guard (`with_strict_read_guard` / `untracked_batch`).

///|
/// Classification of an external or lifecycle root fact entering the system.
#derive(Eq, Hash, Debug)
pub(all) enum FactKind {
  Input
  CommandResult
  Subscription
  External
  Lifecycle
}

///|
pub extend FactKind with Eq::{equal, not_equal}

///|
pub extend FactKind with Hash::{hash, hash_combine}

///|
pub extend FactKind with Debug::{to_repr}

///|
pub impl Show for FactKind with fn output(self, logger) {
  let label = match self {
    Input => "Input"
    CommandResult => "CommandResult"
    Subscription => "Subscription"
    External => "External"
    Lifecycle => "Lifecycle"
  }
  logger.write_string(label)
}

///|
/// Classification of a derived reactive or command consequence.
#derive(Eq, Hash, Debug)
pub(all) enum ConsequenceKind {
  StateChange
  CommandIssued
  CommandInterrupted
}

///|
pub extend ConsequenceKind with Eq::{equal, not_equal}

///|
pub extend ConsequenceKind with Hash::{hash, hash_combine}

///|
pub extend ConsequenceKind with Debug::{to_repr}

///|
pub impl Show for ConsequenceKind with fn output(self, logger) {
  let label = match self {
    StateChange => "StateChange"
    CommandIssued => "CommandIssued"
    CommandInterrupted => "CommandInterrupted"
  }
  logger.write_string(label)
}

///|
/// Compact unboxed identifier linking root facts and derived consequences.
/// `CauseId::none()` (`0L`) represents an untraced/disabled cause.
#derive(Eq, Hash, Debug)
pub struct CauseId(Int64)

///|
pub extend CauseId with Eq::{equal, not_equal}

///|
pub extend CauseId with Hash::{hash, hash_combine}

///|
pub extend CauseId with Debug::{to_repr}

///|
pub impl Show for CauseId with fn output(self, logger) {
  logger.write_string("CauseId(\{self.0})")
}

///|
/// Sentinel `CauseId` indicating no active cause (disabled or unattributed).
pub fn CauseId::none() -> CauseId {
  CauseId(0L)
}

///|
/// Return the raw 64-bit integer value of this `CauseId`.
pub fn CauseId::raw(self : CauseId) -> Int64 {
  self.0
}

///|
/// Return whether this `CauseId` is non-zero (valid).
pub fn CauseId::is_valid(self : CauseId) -> Bool {
  self.0 > 0L
}

///|
/// Whether a `CausalEntry` represents a root/external fact or a derived consequence.
#derive(Eq, Debug)
pub(all) enum CausalEventKind {
  Fact(FactKind)
  Consequence(ConsequenceKind)
}

///|
pub extend CausalEventKind with Eq::{equal, not_equal}

///|
pub extend CausalEventKind with Debug::{to_repr}

///|
pub impl Show for CausalEventKind with fn output(self, logger) {
  match self {
    Fact(k) => logger.write_string("Fact(\{k})")
    Consequence(k) => logger.write_string("Consequence(\{k})")
  }
}

///|
/// Single causal record stored inside a bounded `CausalRing`.
/// Acyclic: holds only scalars, CauseId, CausalEventKind, and immutable String.
#unsafe_cycle_free
#derive(Eq, Debug)
pub(all) struct CausalEntry {
  seq : Int64
  cause : CauseId
  root : CauseId
  parent : CauseId
  frame : Int64
  kind : CausalEventKind
  label : String
}

///|
pub extend CausalEntry with Eq::{equal, not_equal}

///|
pub extend CausalEntry with Debug::{to_repr}

///|
/// Bounded ring buffer tracking root facts and derived consequences across frames/batches.
///
/// Disabled by default (`enabled = false`): allocates zero buffer slots and
/// performs zero entries/allocations on `record_fact` / `record_consequence`.
pub struct CausalRing {
  priv mut enabled : Bool
  priv capacity : Int32
  priv entries : Array[CausalEntry]
  priv mut head : Int32
  priv mut count : Int32
  priv mut next_seq : Int64
  priv mut total_recorded : Int64
  priv mut frame : Int64
  priv mut active_cause : CauseId
  priv mut active_root : CauseId
}

///|
/// Create a new `CausalRing` with fixed `capacity` (clamped to `>= 1`).
/// Defaults to `enabled = false` for zero overhead when disabled.
pub fn CausalRing::new(
  capacity~ : Int32 = 256,
  enabled~ : Bool = false,
) -> CausalRing {
  let cap = if capacity < 1 { 1 } else { capacity }
  {
    enabled,
    capacity: cap,
    entries: [],
    head: 0,
    count: 0,
    next_seq: 1L,
    total_recorded: 0L,
    frame: 0L,
    active_cause: CauseId::none(),
    active_root: CauseId::none(),
  }
}

///|
/// Return whether causal recording is currently enabled.
pub fn CausalRing::is_enabled(self : CausalRing) -> Bool {
  self.enabled
}

///|
/// Enable or disable causal recording at runtime.
pub fn CausalRing::set_enabled(self : CausalRing, enabled : Bool) -> Unit {
  self.enabled = enabled
}

///|
/// Return the maximum number of entries retained by this ring buffer.
pub fn CausalRing::capacity(self : CausalRing) -> Int32 {
  self.capacity
}

///|
/// Return the number of entries currently stored in this ring buffer (`0` when disabled/empty).
pub fn CausalRing::len(self : CausalRing) -> Int32 {
  self.count
}

///|
/// Return the cumulative number of entries recorded while enabled (`0L` when disabled/unused).
pub fn CausalRing::total_recorded(self : CausalRing) -> Int64 {
  self.total_recorded
}

///|
/// Return how many oldest entries were evicted due to ring capacity wraparound.
pub fn CausalRing::dropped_count(self : CausalRing) -> Int64 {
  let stored = self.count.to_int64()
  if self.total_recorded > stored {
    self.total_recorded - stored
  } else {
    0L
  }
}

///|
/// Return the current logical frame/batch counter.
pub fn CausalRing::frame(self : CausalRing) -> Int64 {
  self.frame
}

///|
/// Advance the logical frame/batch counter by 1 and return the new frame index.
pub fn CausalRing::advance_frame(self : CausalRing) -> Int64 {
  self.frame += 1L
  self.frame
}

///|
/// Return the currently active `CauseId` (or `CauseId::none()`).
pub fn CausalRing::current_cause(self : CausalRing) -> CauseId {
  self.active_cause
}

///|
/// Return the root `CauseId` associated with the currently active cause.
pub fn CausalRing::current_root(self : CausalRing) -> CauseId {
  self.active_root
}

///|
fn CausalRing::find_entry(self : CausalRing, cause : CauseId) -> CausalEntry? {
  if !cause.is_valid() || self.count == 0 {
    return None
  }
  let id = cause.0
  let first_seq = self.next_seq - self.count.to_int64()
  if id < first_seq || id >= self.next_seq {
    return None
  }
  let offset = (id - first_seq).to_int()
  let len = self.entries.length()
  let start = if len == self.capacity { self.head } else { 0 }
  let idx = (start + offset) % len
  let entry = self.entries[idx]
  if entry.cause.0 == id {
    Some(entry)
  } else {
    None
  }
}

///|
/// Resolve the root `CauseId` for `cause` if known in the active ring, or `cause`
/// itself if valid and untracked, or `CauseId::none()` when invalid.
pub fn CausalRing::root_of(self : CausalRing, cause : CauseId) -> CauseId {
  if !cause.is_valid() {
    return CauseId::none()
  }
  match self.find_entry(cause) {
    Some(e) => e.root
    None => cause
  }
}

///|
#owned(label)
fn CausalRing::push_entry(
  self : CausalRing,
  parent : CauseId,
  root_hint : CauseId,
  kind : CausalEventKind,
  label : String,
) -> CauseId {
  let seq = self.next_seq
  self.next_seq = seq + 1L
  self.total_recorded += 1L
  let cause = CauseId(seq)
  let root = if root_hint.is_valid() { root_hint } else { cause }
  let entry : CausalEntry = {
    seq,
    cause,
    root,
    parent,
    frame: self.frame,
    kind,
    label,
  }
  if self.entries.length() < self.capacity {
    self.entries.push(entry)
    self.count = self.entries.length()
  } else {
    self.entries[self.head] = entry
    self.head = (self.head + 1) % self.capacity
    self.count = self.capacity
  }
  cause
}

///|
/// Record a fresh root `FactKind` with no parent (`parent = CauseId::none()`).
/// Returns `CauseId::none()` immediately with zero allocation when disabled.
pub fn CausalRing::record_root_fact(
  self : CausalRing,
  kind : FactKind,
  label~ : String = "",
) -> CauseId {
  if !self.enabled {
    return CauseId::none()
  }
  self.push_entry(CauseId::none(), CauseId::none(), Fact(kind), label)
}

///|
/// Record a `FactKind`, linking to `parent` (if valid) or the active cause (if any),
/// otherwise starting a new root fact. Returns `CauseId::none()` when disabled.
pub fn CausalRing::record_fact(
  self : CausalRing,
  kind : FactKind,
  label~ : String = "",
  parent? : CauseId,
) -> CauseId {
  if !self.enabled {
    return CauseId::none()
  }
  let effective_parent = match parent {
    Some(p) if p.is_valid() => p
    _ => self.active_cause
  }
  let effective_root = if effective_parent.is_valid() {
    self.root_of(effective_parent)
  } else {
    CauseId::none()
  }
  self.push_entry(effective_parent, effective_root, Fact(kind), label)
}

///|
/// Record a derived `ConsequenceKind`, linked to `cause` (or the active cause)
/// and resolved back to its root `CauseId`. Returns `CauseId::none()` when disabled.
pub fn CausalRing::record_consequence(
  self : CausalRing,
  kind : ConsequenceKind,
  label~ : String = "",
  cause? : CauseId,
) -> CauseId {
  if !self.enabled {
    return CauseId::none()
  }
  let effective_parent = match cause {
    Some(c) if c.is_valid() => c
    _ => self.active_cause
  }
  let effective_root = if effective_parent.is_valid() {
    self.root_of(effective_parent)
  } else {
    CauseId::none()
  }
  self.push_entry(effective_parent, effective_root, Consequence(kind), label)
}

///|
/// Execute `body` with `cause` installed as the active causal parent (and its
/// resolved root as the active root), restoring the previous cause on exit or raise.
#locals(body)
pub fn[R] CausalRing::with_cause(
  self : CausalRing,
  cause : CauseId,
  body : () -> R raise?,
) -> R raise? {
  if !self.enabled && !cause.is_valid() {
    return body()
  }
  let prev_cause = self.active_cause
  let prev_root = self.active_root
  self.active_cause = cause
  self.active_root = self.root_of(cause)
  defer {
    self.active_cause = prev_cause
    self.active_root = prev_root
  }
  body()
}

///|
/// Record a fresh root `FactKind` (when enabled) and execute `body(root_cause)`
/// with that root cause active across any synchronous batches or consequences.
pub fn[R] CausalRing::with_fact(
  self : CausalRing,
  kind : FactKind,
  label~ : String = "",
  body : (CauseId) -> R raise?,
) -> R raise? {
  if !self.enabled {
    return body(CauseId::none())
  }
  let root = self.record_root_fact(kind, label~)
  self.with_cause(root, () => body(root))
}

///|
/// Return all currently retained entries in chronological order (oldest first).
pub fn CausalRing::entries(self : CausalRing) -> Array[CausalEntry] {
  if self.count == 0 {
    return []
  }
  let out : Array[CausalEntry] = Array(capacity=self.count)
  let len = self.entries.length()
  let start = if len == self.capacity { self.head } else { 0 }
  for i in 0..<self.count {
    let idx = (start + i) % len
    out.push(self.entries[idx])
  }
  out
}

///|
/// Return all retained entries whose root `CauseId` matches `root`, oldest first.
pub fn CausalRing::entries_for_root(
  self : CausalRing,
  root : CauseId,
) -> Array[CausalEntry] {
  if !root.is_valid() || self.count == 0 {
    return []
  }
  let out : Array[CausalEntry] = []
  let len = self.entries.length()
  let start = if len == self.capacity { self.head } else { 0 }
  for i in 0..<self.count {
    let idx = (start + i) % len
    let e = self.entries[idx]
    if e.root == root {
      out.push(e)
    }
  }
  out
}

///|
/// Reconstruct the causal parent chain ending at `cause`, ordered from root to `cause`.
pub fn CausalRing::chain(
  self : CausalRing,
  cause : CauseId,
) -> Array[CausalEntry] {
  if !cause.is_valid() || self.count == 0 {
    return []
  }
  let rev : Array[CausalEntry] = []
  let mut cur = cause
  let mut steps = 0
  while cur.is_valid() && steps < self.count {
    match self.find_entry(cur) {
      Some(e) => {
        rev.push(e)
        cur = e.parent
        steps += 1
      }
      None => break
    }
  }
  let out : Array[CausalEntry] = Array(capacity=rev.length())
  let mut i = rev.length() - 1
  while i >= 0 {
    out.push(rev[i])
    i -= 1
  }
  out
}

///|
/// Clear all retained entries and reset counters on this `CausalRing`.
pub fn CausalRing::clear(self : CausalRing) -> Unit {
  self.entries.clear()
  self.head = 0
  self.count = 0
  self.total_recorded = 0L
  self.active_cause = CauseId::none()
  self.active_root = CauseId::none()
}

///|
/// Diagnostic record of a bare untracked reactive `.get()` caught by
/// `Graph::with_strict_read_guard`.
/// Acyclic: holds only Int32 and immutable String.
#unsafe_cycle_free
#derive(Eq, Debug)
pub(all) struct UntrackedRead {
  node_id : Int32
  kind : String
}

///|
pub extend UntrackedRead with Eq::{equal, not_equal}

///|
pub extend UntrackedRead with Debug::{to_repr}

///|
pub impl Show for UntrackedRead with fn output(self, logger) {
  logger.write_string("UntrackedRead(\{self.kind}, node=\{self.node_id})")
}

///|
/// Return this graph's attached `CausalRing`.
pub fn Graph::causal_ring(self : Graph) -> CausalRing {
  self.causal
}

///|
/// Enable causal recording on this graph (allocating a ring with optional `capacity`
/// if not yet configured).
pub fn Graph::enable_causal(self : Graph, capacity? : Int32) -> Unit {
  match capacity {
    Some(cap) if cap != self.causal.capacity() => {
      let replacement = CausalRing::new(capacity=cap, enabled=true)
      self.causal = replacement
    }
    _ => self.causal.set_enabled(true)
  }
}

///|
/// Disable causal recording on this graph (zero overhead for subsequent operations).
pub fn Graph::disable_causal(self : Graph) -> Unit {
  self.causal.set_enabled(false)
}

///|
/// Record a `FactKind` on this graph's `CausalRing`.
pub fn Graph::record_fact(
  self : Graph,
  kind : FactKind,
  label~ : String = "",
  parent? : CauseId,
) -> CauseId {
  self.causal.record_fact(kind, label~, parent?)
}

///|
/// Record a fresh root `FactKind` on this graph's `CausalRing`.
pub fn Graph::record_root_fact(
  self : Graph,
  kind : FactKind,
  label~ : String = "",
) -> CauseId {
  self.causal.record_root_fact(kind, label~)
}

///|
/// Record a `ConsequenceKind` on this graph's `CausalRing`.
pub fn Graph::record_consequence(
  self : Graph,
  kind : ConsequenceKind,
  label~ : String = "",
  cause? : CauseId,
) -> CauseId {
  self.causal.record_consequence(kind, label~, cause?)
}

///|
/// Run `body` with `cause` active on this graph's `CausalRing`.
pub fn[R] Graph::with_cause(
  self : Graph,
  cause : CauseId,
  body : () -> R raise?,
) -> R raise? {
  self.causal.with_cause(cause, body)
}

///|
/// Record a root `FactKind` and run `body(root_cause)` with it active on this graph.
pub fn[R] Graph::with_fact(
  self : Graph,
  kind : FactKind,
  label~ : String = "",
  body : (CauseId) -> R raise?,
) -> R raise? {
  self.causal.with_fact(kind, label~, body)
}

///|
/// Advance this graph's causal frame counter by 1 and return the new frame index.
pub fn Graph::advance_causal_frame(self : Graph) -> Int64 {
  self.causal.advance_frame()
}

///|
#inline
fn Graph::check_read_guard(
  self : Graph,
  node_id : Int32,
  kind : String,
) -> Unit {
  if self.strict_read_depth > 0 {
    self.check_read_guard_slow(node_id, kind)
  }
}

///|
#inline(never)
fn Graph::check_read_guard_slow(
  self : Graph,
  node_id : Int32,
  kind : String,
) -> Unit {
  if self.untracked_depth == 0 && self.topo.listener() < 0 {
    let info : UntrackedRead = { node_id, kind, }
    self.untracked_reads.push(info)
    match self.strict_handler {
      Some(cb) => cb(info)
      None => ()
    }
    if self.strict_abort {
      abort("untracked reactive read (\{kind}) inside strict read guard")
    }
  }
}

///|
/// Execute `body` under the strict untracked-read diagnostic guard.
///
/// Any bare reactive `.get()` / `.select()` executed when no reactive observer
/// is listening (`listener < 0`) and outside `untracked_batch` / `untrack` is
/// recorded (and optionally reported via `on_violation` or aborted when
/// `abort_on_violation` is `true`).
#locals(body)
pub fn[R] Graph::with_strict_read_guard(
  self : Graph,
  body : () -> R raise?,
  on_violation? : (UntrackedRead) -> Unit,
  abort_on_violation? : Bool,
) -> R raise? {
  self.strict_read_depth = @ReactiveKernel.depth_inc(self.strict_read_depth)
  let prev_handler = self.strict_handler
  let prev_abort = self.strict_abort
  match on_violation {
    Some(cb) => self.strict_handler = Some(cb)
    None => ()
  }
  match abort_on_violation {
    Some(flag) => self.strict_abort = flag
    None => ()
  }
  defer {
    self.strict_read_depth = @ReactiveKernel.depth_dec_saturating(
      self.strict_read_depth,
    )
    self.strict_handler = prev_handler
    self.strict_abort = prev_abort
  }
  body()
}

///|
/// Execute `body` in an explicit untracked batch: suppresses dependency tracking,
/// batches any signal writes, and keeps `with_strict_read_guard` silent for
/// intentional snapshot `.get()` reads inside view-build scopes.
pub fn[R] Graph::untracked_batch(
  self : Graph,
  body : () -> R raise?,
) -> R raise? {
  self.untracked_depth = @ReactiveKernel.depth_inc(self.untracked_depth)
  defer {
    self.untracked_depth = @ReactiveKernel.depth_dec_saturating(
      self.untracked_depth,
    )
  }
  self.topo.untrack(() => self.topo.batch(body))
}

///|
/// Drain and return all `UntrackedRead` diagnostics captured since the last call.
pub fn Graph::take_untracked_reads(self : Graph) -> Array[UntrackedRead] {
  let out = self.untracked_reads.copy()
  self.untracked_reads.clear()
  out
}

///|
/// Return the number of currently buffered `UntrackedRead` diagnostics.
pub fn Graph::untracked_read_count(self : Graph) -> Int32 {
  self.untracked_reads.length()
}

///|
/// Clear all buffered `UntrackedRead` diagnostics.
pub fn Graph::clear_untracked_reads(self : Graph) -> Unit {
  self.untracked_reads.clear()
}

///|
/// Run `body` under `Graph::default_graph()`'s strict untracked-read diagnostic guard.
pub fn[R] with_strict_read_guard(
  body : () -> R raise?,
  on_violation? : (UntrackedRead) -> Unit,
  abort_on_violation? : Bool,
) -> R raise? {
  Graph::default_graph().with_strict_read_guard(
    body,
    on_violation?,
    abort_on_violation?,
  )
}

///|
/// Run `body` inside an untracked batch on `Graph::default_graph()`.
pub fn[R] untracked_batch(body : () -> R raise?) -> R raise? {
  Graph::default_graph().untracked_batch(body)
}
