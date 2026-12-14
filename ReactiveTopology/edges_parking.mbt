/// - **Overlay**: higher-order — Dependency edge tracking, speculative-tail reuse, zero-node projections, owner parking, and iterative downstream marking.

///|
fn Node::ensure_src_proj(self : Node) -> Array[(() -> Bool)?] {
  match self.src_proj {
    Some(arr) => arr
    None => {
      let arr : Array[(() -> Bool)?] = Array::make(self.src.length(), None)
      self.src_proj = Some(arr)
      arr
    }
  }
}

///|
fn Node::ensure_obs_proj(self : Node) -> Array[(() -> Bool)?] {
  match self.obs_proj {
    Some(arr) => arr
    None => {
      let arr : Array[(() -> Bool)?] = Array::make(self.obs.length(), None)
      self.obs_proj = Some(arr)
      arr
    }
  }
}

///|
fn Topology::swap_src_slots(
  self : Topology,
  l : Int32,
  a : Int32,
  b : Int32,
) -> Unit {
  if a == b {
    return
  }
  let ln = self.nodes[l]
  let edge_a = ln.src[a]
  let edge_b = ln.src[b]
  ln.src[a] = edge_b
  ln.src[b] = edge_a
  match ln.src_proj {
    Some(sp) => {
      let pa = sp[a]
      sp[a] = sp[b]
      sp[b] = pa
    }
    None => ()
  }
  self.nodes[edge_b.node].obs[edge_b.back_slot] = { node: l, back_slot: a, }
  self.nodes[edge_a.node].obs[edge_a.back_slot] = { node: l, back_slot: b, }
}

///|
fn Topology::has_confirmed_plain_source(
  self : Topology,
  l : Int32,
  id : Int32,
  cursor : Int32,
) -> Bool {
  if cursor <= 0 {
    return false
  }
  let ln = self.nodes[l]
  match ln.src_proj {
    None => {
      if ln.src[cursor - 1].node == id {
        return true
      }
      if ln.seen_at >= 0L && self.seen_stamp[id] == ln.seen_at {
        return true
      }
      for i in 0..<(cursor - 1) {
        if ln.src[i].node == id {
          if ln.seen_at >= 0L {
            self.seen_stamp[id] = ln.seen_at
          }
          return true
        }
      }
      false
    }
    Some(sp) => {
      if ln.src[cursor - 1].node == id && sp[cursor - 1] is None {
        return true
      }
      if ln.seen_at >= 0L && self.seen_stamp[id] == ln.seen_at {
        return true
      }
      for i in 0..<(cursor - 1) {
        if ln.src[i].node == id && sp[i] is None {
          if ln.seen_at >= 0L {
            self.seen_stamp[id] = ln.seen_at
          }
          return true
        }
      }
      false
    }
  }
}

///|
fn Topology::record_confirmed_plain_source(
  self : Topology,
  l : Int32,
  id : Int32,
  new_cursor : Int32,
) -> Unit {
  let ln = self.nodes[l]
  if ln.seen_at >= 0L {
    self.seen_stamp[id] = ln.seen_at
    return
  }
  self.next_seen_stamp = self.next_seen_stamp + 1L
  let stamp = self.next_seen_stamp
  ln.seen_at = stamp
  match ln.src_proj {
    None =>
      for i in 0..<new_cursor {
        self.seen_stamp[ln.src[i].node] = stamp
      }
    Some(sp) =>
      for i in 0..<new_cursor {
        if sp[i] is None {
          self.seen_stamp[ln.src[i].node] = stamp
        }
      }
  }
}

///|
fn Topology::track(self : Topology, id : Int32) -> Unit {
  let l = self.listener
  if !is_node(l) || self.nodes[l].is_disposed() {
    return
  }
  let ln = self.nodes[l]
  let cursor = if ln.is_running() { ln.track_cursor } else { ln.src.length() }
  let len = ln.src.length()
  if cursor < len && ln.src[cursor].node == id {
    let is_plain = match ln.src_proj {
      None => true
      Some(sp) => sp[cursor] is None
    }
    if is_plain {
      let next_cursor = cursor + 1
      ln.track_cursor = next_cursor
      if next_cursor > 16 {
        self.record_confirmed_plain_source(l, id, next_cursor)
      }
      self.stats_edge_reuses = sat_inc(self.stats_edge_reuses)
      return
    }
  }
  if self.has_confirmed_plain_source(l, id, cursor) {
    return
  }
  if cursor < len {
    let tail_scan_end = if len - cursor <= 8 { len } else { cursor + 8 }
    for k in cursor..<tail_scan_end {
      if ln.src[k].node == id {
        let is_plain = match ln.src_proj {
          None => true
          Some(sp) => sp[k] is None
        }
        if is_plain {
          self.swap_src_slots(l, cursor, k)
          let next_cursor = cursor + 1
          ln.track_cursor = next_cursor
          if next_cursor > 16 {
            self.record_confirmed_plain_source(l, id, next_cursor)
          }
          self.stats_edge_reuses = sat_inc(self.stats_edge_reuses)
          return
        }
      }
    }
  }
  let src = self.nodes[id]
  let slot = src.obs.length()
  ln.src.push({ node: id, back_slot: slot, })
  match ln.src_proj {
    Some(sp) => sp.push(None)
    None => ()
  }
  src.obs.push({ node: l, back_slot: len, })
  match src.obs_proj {
    Some(op) => op.push(None)
    None => ()
  }
  if cursor < len {
    self.swap_src_slots(l, cursor, len)
  }
  let next_cursor = cursor + 1
  ln.track_cursor = next_cursor
  if next_cursor > 16 {
    self.record_confirmed_plain_source(l, id, next_cursor)
  }
  self.stats_edge_allocs = sat_inc(self.stats_edge_allocs)
}

///|
/// Record a zero-node projection edge from `id` to the active listener whose
/// predicate `differs` returns `true` only when the projected value changed.
pub fn Topology::track_projected(
  self : Topology,
  id : Int32,
  differs : () -> Bool,
) -> Unit {
  let l = self.listener
  if !is_node(l) || self.nodes[l].is_disposed() {
    return
  }
  let ln = self.nodes[l]
  let cursor = if ln.is_running() { ln.track_cursor } else { ln.src.length() }
  if self.has_confirmed_plain_source(l, id, cursor) {
    return
  }
  let len = ln.src.length()
  let proj = Some(differs)
  if cursor < len && ln.src[cursor].node == id {
    match ln.src_proj {
      Some(sp) if sp[cursor] is Some(_) => {
        sp[cursor] = proj
        let src = self.nodes[id]
        let slot = ln.src[cursor].back_slot
        let op = src.ensure_obs_proj()
        op[slot] = proj
        ln.track_cursor = cursor + 1
        self.stats_edge_reuses = sat_inc(self.stats_edge_reuses)
        return
      }
      _ => ()
    }
  }
  let src = self.nodes[id]
  let sp = ln.ensure_src_proj()
  let op = src.ensure_obs_proj()
  let slot = src.obs.length()
  ln.src.push({ node: id, back_slot: slot, })
  sp.push(proj)
  src.obs.push({ node: l, back_slot: len, })
  op.push(proj)
  if cursor < len {
    self.swap_src_slots(l, cursor, len)
  }
  ln.track_cursor = cursor + 1
  self.stats_edge_allocs = sat_inc(self.stats_edge_allocs)
}

///|
fn Topology::truncate_sources(
  self : Topology,
  id : Int32,
  keep_len : Int32,
) -> Unit {
  let n = self.nodes[id]
  for ; n.src.length() > keep_len; {
    let edge = n.src.unsafe_pop()
    let src = edge.node
    let slot = edge.back_slot
    match n.src_proj {
      Some(sp) => {
        sp[sp.length() - 1] = None
        ignore(sp.unsafe_pop())
      }
      None => ()
    }
    let s = self.nodes[src]
    if s.obs.length() == 0 {
      continue
    }
    let last_edge = s.obs.unsafe_pop()
    let last = last_edge.node
    let last_back = last_edge.back_slot
    let last_proj = match s.obs_proj {
      Some(op) => {
        let last_idx = op.length() - 1
        let p = op[last_idx]
        op[last_idx] = None
        ignore(op.unsafe_pop())
        p
      }
      None => None
    }
    if slot < s.obs.length() {
      s.obs[slot] = last_edge
      match s.obs_proj {
        Some(op) => op[slot] = last_proj
        None => ()
      }
      self.nodes[last].src[last_back] = { node: src, back_slot: slot, }
    }
    if s.obs.is_empty() {
      s.obs_proj = None
    }
  }
  if keep_len == 0 {
    n.src_proj = None
  }
  n.track_cursor = n.src.length()
}

///|
fn Topology::unlink_sources(self : Topology, id : Int32) -> Unit {
  self.truncate_sources(id, 0)
  self.nodes[id].seen_at = -1L
}

///|
fn Topology::unlink_observers(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  for ; n.obs.length() > 0; {
    let obs_edge = n.obs.unsafe_pop()
    let o = obs_edge.node
    let mut slot = obs_edge.back_slot
    match n.obs_proj {
      Some(op) => {
        op[op.length() - 1] = None
        ignore(op.unsafe_pop())
      }
      None => ()
    }
    let on = self.nodes[o]
    if on.src.length() == 0 {
      continue
    }
    if on.is_running() && slot < on.track_cursor {
      let boundary = on.track_cursor - 1
      on.track_cursor = boundary
      self.seen_stamp[id] = -1L
      if slot != boundary {
        let b_edge = on.src[boundary]
        on.src[slot] = b_edge
        match on.src_proj {
          Some(sp) => sp[slot] = sp[boundary]
          None => ()
        }
        self.nodes[b_edge.node].obs[b_edge.back_slot] = {
          node: o,
          back_slot: slot,
        }
        slot = boundary
      }
    }
    let last_edge = on.src.unsafe_pop()
    let last = last_edge.node
    let last_back = last_edge.back_slot
    let last_proj = match on.src_proj {
      Some(sp) => {
        let last_idx = sp.length() - 1
        let p = sp[last_idx]
        sp[last_idx] = None
        ignore(sp.unsafe_pop())
        p
      }
      None => None
    }
    if slot < on.src.length() {
      on.src[slot] = last_edge
      match on.src_proj {
        Some(sp) => sp[slot] = last_proj
        None => ()
      }
      self.nodes[last].obs[last_back] = { node: o, back_slot: slot, }
    }
    if on.src.is_empty() {
      on.src_proj = None
    }
    if !on.is_running() {
      on.track_cursor = on.src.length()
    }
  }
  n.obs_proj = None
}

///|
fn Topology::drop_own_context(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  let mut cur = n.context
  for ;; {
    match cur {
      Some(f) if f.origin == id => {
        (f.release)()
        cur = f.parent
      }
      _ => break
    }
  }
  n.context = cur
}

///|
fn Topology::drop_context(self : Topology, id : Int32) -> Unit {
  self.drop_own_context(id)
  self.nodes[id].context = None
}

///|
fn Topology::detach_from_owner(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  let owner = n.owner
  let slot = n.owner_slot
  n.owner = NONE
  n.owner_slot = -1
  if !is_node(owner) || slot < 0 {
    return
  }
  match self.nodes[owner].owned {
    Some(owned) if slot < owned.length() => {
      let last = owned.unsafe_pop()
      if slot < owned.length() {
        owned[slot] = last
        if self.live(last.id, last.gen) {
          self.nodes[last.id].owner_slot = slot
        }
      }
    }
    _ => ()
  }
}

///|
fn Topology::drop_run(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  n.run = None
  match n.on_release {
    Some(f) => {
      n.on_release = None
      f()
    }
    None => ()
  }
}

///|
fn Topology::clear_parking(self : Topology, id : Int32) -> Unit {
  match self.nodes[id].parking {
    Some(p) => {
      if p.parked {
        p.parked = false
        self.parked_count -= 1
      }
      p.deferred.clear()
      self.nodes[id].parking = None
    }
    None => ()
  }
}

///|
fn Topology::release(self : Topology, id : Int32) -> Unit {
  self.clear_parking(id)
  self.drop_context(id)
  self.drop_run(id)
  let n = self.nodes[id]
  n.kind = Free
  n.set_handle(false)
  n.set_disposed(true)
  self.free.push(id)
}

///|
fn Topology::ensure_parking(self : Topology, owner : Int32) -> Parking {
  match self.nodes[owner].parking {
    Some(p) => p
    None => {
      let p : Parking = { guard_id: NONE, parked: false, deferred: [], }
      self.nodes[owner].parking = Some(p)
      p
    }
  }
}

///|
fn defer_to_parking(p : Parking, id : Int32, gen : Int32) -> Unit {
  let entry : NodeEntry = { id, gen, }
  if !p.deferred.contains(entry) {
    p.deferred.push(entry)
  }
}

///|
fn Topology::held_back(self : Topology, id : Int32) -> Parking? {
  let mut at = id
  while is_node(at) {
    let n = self.nodes[at]
    match n.parking {
      Some(p) if p.parked => return Some(p)
      _ => ()
    }
    at = n.owner
  }
  None
}

///|
/// Freeze computations owned under `owner` until `unpark` is called.
pub fn Topology::park(self : Topology, owner : Int32) -> Unit {
  if !is_node(owner) || self.nodes[owner].is_disposed() {
    return
  }
  let p = self.ensure_parking(owner)
  if !p.parked {
    p.parked = true
    self.parked_count += 1
  }
}

///|
/// Resume `owner` and flush any dirty computations deferred while it was parked.
pub fn Topology::unpark(self : Topology, owner : Int32) -> Unit {
  if !is_node(owner) || self.nodes[owner].is_disposed() {
    return
  }
  match self.nodes[owner].parking {
    None => ()
    Some(p) => {
      if p.parked {
        p.parked = false
        self.parked_count -= 1
      }
      if p.deferred.is_empty() {
        return
      }
      let deferred = p.deferred.copy()
      p.deferred.clear()
      self.run_updates(false, () => {
        for entry in deferred {
          if self.live(entry.id, entry.gen) {
            let cn = self.nodes[entry.id]
            if !cn.is_disposed() && cn.state != CLEAN {
              if cn.kind == Memo {
                self.queue_update(entry.id)
              } else if cn.is_computation() {
                self.queue_effect(entry.id)
              }
            }
          }
        }
      })
    }
  }
}

///|
/// Associate a guard computation `guard_id` with `owner`: `guard_id` is brought
/// up to date before any computation under `owner` executes.
pub fn Topology::set_park_guard(
  self : Topology,
  owner : Int32,
  guard_id : Int32,
) -> Unit {
  if !is_node(owner) || self.nodes[owner].is_disposed() {
    return
  }
  let p = self.ensure_parking(owner)
  p.guard_id = guard_id
}

///|
/// Return whether `owner` is currently parked.
pub fn Topology::is_parked(self : Topology, owner : Int32) -> Bool {
  if !is_node(owner) || self.nodes[owner].is_disposed() {
    return false
  }
  match self.nodes[owner].parking {
    Some(p) => p.parked
    None => false
  }
}

///|
/// Return the number of currently parked owners in this topology.
pub fn Topology::parked_count(self : Topology) -> Int32 {
  self.parked_count
}

///|
fn Topology::mark_downstream(self : Topology, id : Int32) -> Unit {
  let stack = self.dirty_stack
  let base = stack.length()
  stack.push(id)
  while stack.length() > base {
    let cur = stack.unsafe_pop()
    let cn = self.nodes[cur]
    let len = cn.obs.length()
    if len == 0 {
      continue
    }
    let queued_base = stack.length()
    for i in 0..<len {
      let edge = cn.obs[i]
      let o = edge.node
      let back_slot = edge.back_slot
      let on = self.nodes[o]
      if @ReactiveKernel.downstream_should_mark_pending(
          on.state,
          on.is_disposed(),
          on.is_running() && back_slot >= on.track_cursor,
        ) {
        on.state = PENDING
        self.stats_dirtyings = sat_inc(self.stats_dirtyings)
        if on.kind == Memo {
          if !on.is_lazy_eval() {
            self.queue_update(o)
          }
        } else {
          self.queue_effect(o)
        }
        if on.obs.length() > 0 {
          stack.push(o)
        }
      }
    }
    let mut hi = stack.length() - 1
    if hi > queued_base {
      let mut lo = queued_base
      while lo < hi {
        let tmp = stack[lo]
        stack[lo] = stack[hi]
        stack[hi] = tmp
        lo += 1
        hi -= 1
      }
    }
  }
}
