/// - **Overlay**: raii-async — Push-pull topological update scheduler (`run_updates`, `look_upstream`, `notify`, `read`, `batch`, `with_root`).

///|
/// Execute `f` inside a reactive update round. When `init` is `false`, signal
/// writes queue memos and effects until the outermost round completes; when
/// `init` is `true`, newly created memos and render effects execute immediately
/// while user effects wait for the end of the round.
#locals(f)
pub fn[R] Topology::run_updates(
  self : Topology,
  init : Bool,
  f : () -> R raise?,
) -> R raise? {
  if self.updates is Some(_) {
    return f()
  }
  if !init {
    self.updates = Some(self.take_queue())
  }
  let wait = if self.effects is Some(_) {
    true
  } else {
    self.effects = Some(self.take_queue())
    false
  }
  self.exec = @ReactiveKernel.epoch_next(self.exec)
  defer {
    self.complete_updates(wait)
    if !wait {
      self.runs = 0L
      if self.notified_in_round {
        self.notified_in_round = false
        match self.on_schedule {
          Some(cb) => cb()
          None => ()
        }
      }
    }
  }
  f()
}

///|
fn Topology::complete_updates(self : Topology, wait : Bool) -> Unit {
  self.run_queued_updates()
  if wait {
    return
  }
  let mut deferred_user = self.take_queue()
  for ;; {
    let effects = match self.effects {
      Some(q) => q
      None => break
    }
    self.effects = None
    if effects.length() == 0 {
      self.recycle_queue(effects)
      if deferred_user.length() == 0 {
        break
      }
      let user_batch = deferred_user
      deferred_user = self.take_queue()
      self.updates = Some(self.take_queue())
      self.effects = Some(self.take_queue())
      self.exec = @ReactiveKernel.epoch_next(self.exec)
      for entry in user_batch {
        if self.live(entry.id, entry.gen) &&
          self.nodes[entry.id].kind == UserEffect {
          self.nodes[entry.id].queued_at = -1L
          if !self.count_run() {
            break
          }
          self.run_top(entry.id)
        }
      }
      self.recycle_queue(user_batch)
      self.run_queued_updates()
      continue
    }
    self.updates = Some(self.take_queue())
    self.effects = Some(self.take_queue())
    self.exec = @ReactiveKernel.epoch_next(self.exec)
    self.run_render_effects(effects, deferred_user)
    self.recycle_queue(effects)
    self.run_queued_updates()
  }
  self.recycle_queue(deferred_user)
}

///|
fn Topology::run_queued_updates(self : Topology) -> Unit {
  let mut i = 0
  for ;; {
    match self.updates {
      Some(q) if i < q.length() => {
        let entry = q[i]
        i += 1
        if !self.live(entry.id, entry.gen) {
          continue
        }
        self.nodes[entry.id].queued_at = -1L
        if !self.count_run() {
          break
        }
        self.run_top(entry.id)
      }
      _ => break
    }
  }
  match self.updates {
    Some(q) => {
      self.updates = None
      self.recycle_queue(q)
    }
    None => ()
  }
}

///|
fn Topology::count_run(self : Topology) -> Bool {
  self.runs += 1L
  if self.runs <= MAX_RUNS {
    return true
  }
  match self.updates {
    Some(q) => q.clear()
    None => ()
  }
  match self.effects {
    Some(q) => q.clear()
    None => ()
  }
  self.runaway = true
  false
}

///|
fn Topology::run_render_effects(
  self : Topology,
  effects : Array[NodeEntry],
  deferred_user : Array[NodeEntry],
) -> Unit {
  for entry in effects {
    if !self.live(entry.id, entry.gen) {
      continue
    }
    self.nodes[entry.id].queued_at = -1L
    if self.nodes[entry.id].kind == UserEffect {
      deferred_user.push(entry)
    } else {
      if !self.count_run() {
        break
      }
      self.run_top(entry.id)
    }
  }
}

///|
fn Topology::run_top(self : Topology, id : Int32) -> Unit {
  let node = self.nodes[id]
  if node.state == CLEAN || node.is_disposed() || !node.is_computation() {
    return
  }
  while self.nodes[id].state == PENDING && !self.nodes[id].is_disposed() {
    self.look_upstream(id, NONE)
  }
  if self.nodes[id].state != STALE || self.nodes[id].is_disposed() {
    return
  }
  let n0 = self.nodes[id]
  let owner = n0.owner
  if n0.parking is None {
    if !is_node(owner) {
      self.update_computation(id)
      return
    }
    let pn = self.nodes[owner]
    if pn.parking is None &&
      !is_node(pn.owner) &&
      (
        !pn.is_computation() ||
        (pn.state == CLEAN && pn.updated_at >= self.exec)
      ) {
      self.update_computation(id)
      return
    }
  }
  let buf = self.ancestors_buf
  let base = buf.length()
  defer (while buf.length() > base {
    ignore(buf.unsafe_pop())
  })
  buf.push(id)
  let mut at = owner
  while is_node(at) {
    let n = self.nodes[at]
    if (n.state != CLEAN && n.is_computation()) || n.parking is Some(_) {
      buf.push(at)
    }
    at = n.owner
  }
  let top = buf.length() - 1
  for i = top; i >= base; i = i - 1 {
    let a = buf[i]
    let n = self.nodes[a]
    if n.is_disposed() {
      continue
    }
    match n.parking {
      Some(p) => {
        if is_node(p.guard_id) {
          let gn = self.nodes[p.guard_id]
          if !gn.is_disposed() && gn.state != CLEAN && gn.is_computation() {
            self.run_top(p.guard_id)
          }
        }
        if self.nodes[id].is_disposed() {
          return
        }
        if p.parked {
          if self.nodes[id].state != CLEAN {
            defer_to_parking(p, id, self.nodes[id].generation)
          }
          return
        }
      }
      None => ()
    }
    if !n.is_computation() {
      continue
    }
    if n.state == STALE {
      self.update_computation(a)
    } else if n.state == PENDING {
      let updates = self.updates
      self.updates = None
      defer {
        self.updates = updates
      }
      self.run_updates(false, () => self.look_upstream(a, buf[base]))
    }
  }
}

///|
fn Topology::look_upstream(
  self : Topology,
  id : Int32,
  ignore_id : Int32,
) -> Unit {
  self.nodes[id].state = CLEAN
  self.stats_cleanings = sat_inc(self.stats_cleanings)
  let mut i = 0
  for ;; {
    let n = self.nodes[id]
    if n.is_disposed() || n.state == STALE || i >= n.src.length() {
      break
    }
    let source = n.src[i].node
    i += 1
    let s = self.nodes[source]
    if s.kind != Memo {
      continue
    }
    if (s.state == STALE || s.state == PENDING) && self.parked_count > 0 {
      match self.held_back(source) {
        Some(p) => {
          defer_to_parking(p, source, s.generation)
          continue
        }
        None => ()
      }
    }
    if s.state == STALE {
      if source != ignore_id && !s.is_running() {
        self.run_top(source)
      }
    } else if s.state == PENDING {
      while self.nodes[source].state == PENDING &&
            !self.nodes[source].is_disposed() {
        self.look_upstream(source, ignore_id)
      }
      if self.nodes[source].state == STALE &&
        !self.nodes[source].is_disposed() &&
        source != ignore_id &&
        !self.nodes[source].is_running() {
        self.run_top(source)
      }
    }
  }
}

///|
fn Topology::clean_node_for_rerun(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  n.set_running(true)
  n.track_cursor = 0
  n.seen_at = -1L
  self.drop_own_context(id)
  match self.nodes[id].owned {
    Some(owned) =>
      for ; owned.length() > 0; {
        let entry = owned.unsafe_pop()
        if self.live(entry.id, entry.gen) {
          self.nodes[entry.id].owner_slot = -1
          self.dispose(entry.id)
        }
      }
    None => ()
  }
  match self.nodes[id].cleanups {
    Some(cleanups) => {
      self.nodes[id].cleanups = None
      for ; cleanups.length() > 0; {
        let f = cleanups.unsafe_pop()
        f()
      }
    }
    None => ()
  }
  if !self.nodes[id].is_disposed() {
    self.nodes[id].state = CLEAN
  }
}

///|
/// Clean owned children/cleanups and re-execute computation node `id`.
pub fn Topology::update_computation(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  if n.is_disposed() || n.kind == Free {
    return
  }
  self.clean_node_for_rerun(id)
  if self.nodes[id].is_disposed() || self.nodes[id].kind == Free {
    return
  }
  self.run_computation(id, self.exec)
}

///|
fn Topology::run_computation(self : Topology, id : Int32, time : Int64) -> Unit {
  guard self.nodes[id].run is Some(run) else {
    self.nodes[id].set_running(false)
    return
  }
  self.stats_evaluations = sat_inc(self.stats_evaluations)
  let result = {
    let listener = self.listener
    self.listener = id
    let saved = self.enter_owner(id)
    defer {
      self.listener = listener
      self.leave_owner(saved)
      let n = self.nodes[id]
      n.set_running(false)
      n.seen_at = -1L
    }
    run()
  }
  let n = self.nodes[id]
  if !n.is_disposed() {
    self.truncate_sources(id, n.track_cursor)
  }
  match result {
    Failed(e) => {
      self.failures.push((id, e))
      if n.kind == Memo {
        n.state = CLEAN
        n.set_failed(true)
        match n.owned {
          Some(owned) =>
            for ; owned.length() > 0; {
              let entry = owned.unsafe_pop()
              if self.live(entry.id, entry.gen) {
                self.nodes[entry.id].owner_slot = -1
                self.dispose(entry.id)
              }
            }
          None => ()
        }
      }
      self.nodes[id].updated_at = time + 1L
    }
    _ if n.is_disposed() => ()
    changed => {
      n.set_failed(false)
      if @ReactiveKernel.can_stamp_epoch(n.updated_at, time) {
        let notify = n.updated_at >= 0L && n.kind == Memo
        n.updated_at = time
        if notify && changed is Changed {
          self.notify(id)
        }
      }
    }
  }
}

///|
/// Mark downstream observers of source node `id` dirty (pruning unchanged
/// projection edges) and flush updates/effects at the end of the round.
pub fn Topology::notify(self : Topology, id : Int32) -> Unit {
  if self.nodes[id].obs.length() == 0 {
    return
  }
  self.run_updates(false, () => {
    let mut i = 0
    while i < self.nodes[id].obs.length() {
      let s = self.nodes[id]
      let edge = s.obs[i]
      let o = edge.node
      let back_slot = edge.back_slot
      let proj = match s.obs_proj {
        Some(op) => op[i]
        None => None
      }
      i += 1
      let on = self.nodes[o]
      if on.is_disposed() {
        continue
      }
      if on.is_running() && back_slot >= on.track_cursor {
        continue
      }
      if on.state == STALE && on.queued_at == self.exec {
        continue
      }
      match proj {
        Some(differs) =>
          if !differs() {
            self.stats_projection_prunes = sat_inc(self.stats_projection_prunes)
            continue
          }
        None => ()
      }
      // Verified dirtying decision (@ReactiveKernel.notify_decision): every
      // live observer becomes Dirty and is (re-)queued by kind, so an
      // observer stranded Stale/Pending by a runaway queue clear recovers on
      // the next notification instead of being skipped forever. Duplicate
      // queue entries are harmless: `run_top` no-ops once Clean.
      let decision = @ReactiveKernel.notify_decision(
        on.state,
        on.kind == Memo,
        on.is_lazy_eval(),
        on.is_disposed(),
        on.queued_at == self.exec,
      )
      if decision.propagate {
        self.stats_dirtyings = sat_inc(self.stats_dirtyings)
        if on.obs.length() > 0 {
          self.mark_downstream(o)
        }
      }
      if decision.queue_update {
        self.queue_update(o)
      }
      if decision.queue_effect {
        self.queue_effect(o)
      }
      self.nodes[o].state = decision.next_state
    }
  })
}

///|
/// Bring memo node `id` up to date without recording a dependency edge.
/// Returns `false` when `check_cycle` is `true` and `id` is already running.
pub fn Topology::ensure_memo(
  self : Topology,
  id : Int32,
  check_cycle : Bool,
) -> Bool {
  let n = self.nodes[id]
  if n.kind == Memo && !n.is_disposed() {
    if check_cycle && n.is_running() {
      return false
    }
    if @ReactiveKernel.memo_cache_hit(n.state, n.is_failed()) {
      self.stats_cache_hits = sat_inc(self.stats_cache_hits)
      return true
    }
    if self.parked_count > 0 {
      match self.held_back(id) {
        Some(p) => {
          defer_to_parking(p, id, n.generation)
          return true
        }
        None => ()
      }
    }
    if n.state == STALE || n.is_failed() {
      self.run_updates(false, () => self.update_computation(id))
    } else {
      let updates = self.updates
      self.updates = None
      {
        defer {
          self.updates = updates
        }
        self.run_updates(false, () => {
          while self.nodes[id].state == PENDING && !self.nodes[id].is_disposed() {
            self.look_upstream(id, NONE)
          }
        })
      }
      if self.nodes[id].state == STALE && !self.nodes[id].is_disposed() {
        self.run_updates(false, () => self.update_computation(id))
      } else if !self.nodes[id].is_disposed() && self.nodes[id].state == CLEAN {
        self.stats_cache_hits = sat_inc(self.stats_cache_hits)
      }
    }
  }
  true
}

///|
/// Bring memo node `id` up to date with cycle detection enabled.
pub fn Topology::ensure_memo_cycle(self : Topology, id : Int32) -> Bool {
  self.ensure_memo(id, true)
}

///|
/// Bring memo node `id` up to date and track a dependency edge; returns `false`
/// if a recursive cycle is detected (without recording a self-edge).
pub fn Topology::read_cycle(self : Topology, id : Int32) -> Bool {
  if !self.ensure_memo(id, true) {
    if !self.nodes[id].is_disposed() && self.listener != id {
      self.track(id)
    }
    return false
  }
  if !self.nodes[id].is_disposed() {
    self.track(id)
  }
  true
}

///|
/// Bring node `id` up to date (if it is a memo) and track it in the active listener.
#inline
pub fn Topology::read(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  if n.is_disposed() {
    return
  }
  if n.kind == Memo {
    ignore(self.ensure_memo(id, false))
    if self.nodes[id].is_disposed() {
      return
    }
  }
  if self.listener >= 0 {
    self.track(id)
  }
}

///|
/// Bring node `id` up to date and record a zero-node projection edge whose
/// predicate `differs` returns `true` only when the projected value changed.
pub fn Topology::read_select(
  self : Topology,
  id : Int32,
  differs : () -> Bool,
) -> Unit {
  ignore(self.ensure_memo(id, false))
  if !self.nodes[id].is_disposed() {
    self.track_projected(id, differs)
  }
}

///|
fn Topology::clean_node(self : Topology, id : Int32) -> Unit {
  self.unlink_sources(id)
  match self.nodes[id].owned {
    Some(owned) =>
      for ; owned.length() > 0; {
        let entry = owned.unsafe_pop()
        if self.live(entry.id, entry.gen) {
          self.nodes[entry.id].owner_slot = -1
          self.dispose(entry.id)
        }
      }
    None => ()
  }
  match self.nodes[id].cleanups {
    Some(cleanups) => {
      self.nodes[id].cleanups = None
      for ; cleanups.length() > 0; {
        let f = cleanups.unsafe_pop()
        f()
      }
    }
    None => ()
  }
  self.nodes[id].state = CLEAN
}

///|
/// Dispose node `id`, cascading LIFO cleanups and child disposal, unlinking
/// edges, and releasing its arena slot unless held by an external handle.
pub fn Topology::dispose(self : Topology, id : Int32) -> Unit {
  if !is_node(id) || self.nodes[id].is_disposed() {
    return
  }
  self.nodes[id].set_disposed(true)
  self.stats_disposals = sat_inc(self.stats_disposals)
  self.detach_from_owner(id)
  if self.owner == id {
    self.owner = DISPOSED
  }
  self.nodes[id].set_running(false)
  self.clean_node(id)
  self.unlink_observers(id)
  self.clear_parking(id)
  let n = self.nodes[id]
  n.state = CLEAN
  if n.is_handle() {
    self.drop_run(id)
    self.drop_context(id)
  } else {
    self.release(id)
  }
}

///|
/// Allocate a demand-driven lazy memo node under the current owner without
/// evaluating `run` until first read.
pub fn Topology::lazy_memo_node(
  self : Topology,
  run : () -> Outcome,
  handle~ : Bool = false,
  on_release? : () -> Unit,
) -> Int32 {
  let gone = self.owner == DISPOSED
  let id = self.computation(Memo, run, on_release)
  let n = self.nodes[id]
  n.set_lazy_eval(true)
  n.set_handle(handle)
  if gone {
    self.dispose(id)
  }
  id
}

///|
/// Allocate an eager memo node under the current owner and execute `run` immediately.
pub fn Topology::memo_node(
  self : Topology,
  run : () -> Outcome,
  handle~ : Bool = false,
  on_release? : () -> Unit,
) -> Int32 {
  let gone = self.owner == DISPOSED
  let id = self.computation(Memo, run, on_release)
  self.nodes[id].set_handle(handle)
  if gone {
    self.dispose(id)
  } else {
    self.update_computation(id)
  }
  id
}

///|
/// Allocate an effect node (`Kind::Effect` or `Kind::UserEffect`) under the
/// current owner.
pub fn Topology::effect_node(
  self : Topology,
  kind : Kind,
  run : () -> Outcome,
  on_release? : () -> Unit,
) -> Int32 {
  guard kind is (Effect | UserEffect) else {
    abort("effect_node: kind must be Effect or UserEffect")
  }
  let gone = self.owner == DISPOSED
  let id = self.computation(kind, run, on_release)
  if gone {
    self.dispose(id)
  } else if kind == UserEffect && self.effects is Some(_) {
    self.queue_effect(id)
  } else {
    self.update_computation(id)
  }
  id
}

///|
/// Run `f` without dependency tracking, restoring the active listener on exit or raise.
#locals(f)
pub fn[R] Topology::untrack(self : Topology, f : () -> R raise?) -> R raise? {
  let listener = self.set_listener(NONE)
  defer {
    self.listener = listener
  }
  f()
}

///|
/// Run `f` in a single glitch-free batch round, flushing on exit or raise.
pub fn[R] Topology::batch(self : Topology, f : () -> R raise?) -> R raise? {
  self.run_updates(false, f)
}

///|
/// Run `f` under owner `owner` with tracking disabled, restoring state on exit or raise.
pub fn[R] Topology::with_owner(
  self : Topology,
  owner : Int32,
  f : () -> R raise?,
) -> R raise? {
  let effective = if is_node(owner) && !self.is_live_owner(owner) {
    DISPOSED
  } else {
    owner
  }
  let saved = self.enter_owner(effective)
  let listener = self.set_listener(NONE)
  defer {
    self.leave_owner(saved)
    self.listener = listener
  }
  self.run_updates(true, f)
}

///|
/// Run `f` inside a detached root owner inheriting the current context chain.
/// Returns `(root_id, result)`.
pub fn[R] Topology::with_root(
  self : Topology,
  f : () -> R raise?,
) -> (Int32, R) raise? {
  let id = if self.owner == DISPOSED { DISPOSED } else { self.root_node(false) }
  (id, self.with_owner(id, f))
}

///|
/// Run `f` inside a child scope owner owned by the current owner (disposed
/// automatically when the enclosing owner disposes, or explicitly via `dispose_owner`).
pub fn[R] Topology::with_owned_scope(
  self : Topology,
  f : (Int32) -> R raise?,
) -> R raise? {
  let id = if self.owner == DISPOSED { DISPOSED } else { self.root_node(true) }
  self.with_owner(id, () => f(id))
}

///|
/// Run `f` in a detached root inheriting `owner`'s context chain.
pub fn[R] Topology::with_root_under(
  self : Topology,
  owner : Int32,
  f : () -> R raise?,
) -> (Int32, R) raise? {
  let live = self.is_live_owner(owner)
  let saved = self.enter_owner(if live { owner } else { NONE })
  defer self.leave_owner(saved)
  self.with_root(f)
}

///|
/// Dispose owner `id` with tracking disabled.
pub fn Topology::dispose_owner(self : Topology, id : Int32) -> Unit {
  self.untrack(() => self.dispose(id))
}
