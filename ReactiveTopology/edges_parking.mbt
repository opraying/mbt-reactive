/// - **Overlay**: higher-order — Dependency edge tracking, speculative-tail reuse, zero-node projections, owner parking, and iterative downstream marking.

///|
fn Node::ensure_src_proj(self : Node) -> Array[(() -> Bool)?] {
  match self.src_proj {
    Some(arr) => arr
    None => {
      let arr : Array[(() -> Bool)?] = Array::make(self.src_id.length(), None)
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
      let arr : Array[(() -> Bool)?] = Array::make(self.obs_id.length(), None)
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
  let id_a = ln.src_id[a]
  let slot_a = ln.src_slot[a]
  let id_b = ln.src_id[b]
  let slot_b = ln.src_slot[b]
  ln.src_id[a] = id_b
  ln.src_slot[a] = slot_b
  ln.src_id[b] = id_a
  ln.src_slot[b] = slot_a
  match ln.src_proj {
    Some(sp) => {
      let pa = sp[a]
      sp[a] = sp[b]
      sp[b] = pa
    }
    None => ()
  }
  self.nodes[id_b].obs_slot[slot_b] = a
  self.nodes[id_a].obs_slot[slot_a] = b
}

///|
fn Node::has_confirmed_plain_source(
  self : Node,
  id : Int32,
  cursor : Int32,
) -> Bool {
  if cursor <= 0 {
    return false
  }
  match self.src_proj {
    None => {
      if self.src_id[cursor - 1] == id {
        return true
      }
      match self.src_seen {
        Some(seen) if !seen.is_empty() => seen.contains(id)
        _ => {
          for i in 0..<(cursor - 1) {
            if self.src_id[i] == id {
              return true
            }
          }
          false
        }
      }
    }
    Some(sp) => {
      if self.src_id[cursor - 1] == id && sp[cursor - 1] is None {
        return true
      }
      match self.src_seen {
        Some(seen) if !seen.is_empty() => seen.contains(id)
        _ => {
          for i in 0..<(cursor - 1) {
            if self.src_id[i] == id && sp[i] is None {
              return true
            }
          }
          false
        }
      }
    }
  }
}

///|
fn Node::record_confirmed_plain_source(
  self : Node,
  id : Int32,
  new_cursor : Int32,
) -> Unit {
  let seen = match self.src_seen {
    Some(seen) =>
      if !seen.is_empty() {
        seen[id] = ()
        return
      } else {
        seen
      }
    None => {
      let seen : Map[Int32, Unit] = Map([])
      self.src_seen = Some(seen)
      seen
    }
  }
  match self.src_proj {
    None =>
      for i in 0..<new_cursor {
        seen[self.src_id[i]] = ()
      }
    Some(sp) =>
      for i in 0..<new_cursor {
        if sp[i] is None {
          seen[self.src_id[i]] = ()
        }
      }
  }
}

///|
fn Topology::track(self : Topology, id : Int32) -> Unit {
  let l = self.listener
  if !is_node(l) || self.nodes[l].disposed {
    return
  }
  let ln = self.nodes[l]
  let cursor = if ln.running { ln.track_cursor } else { ln.src_id.length() }
  let len = ln.src_id.length()
  if cursor < len && ln.src_id[cursor] == id {
    let is_plain = match ln.src_proj {
      None => true
      Some(sp) => sp[cursor] is None
    }
    if is_plain {
      let next_cursor = cursor + 1
      ln.track_cursor = next_cursor
      if next_cursor > 16 {
        ln.record_confirmed_plain_source(id, next_cursor)
      }
      self.stats_edge_reuses = sat_inc(self.stats_edge_reuses)
      return
    }
  }
  if ln.has_confirmed_plain_source(id, cursor) {
    return
  }
  if cursor < len {
    let tail_scan_end = if len - cursor <= 8 { len } else { cursor + 8 }
    for k in cursor..<tail_scan_end {
      if ln.src_id[k] == id {
        let is_plain = match ln.src_proj {
          None => true
          Some(sp) => sp[k] is None
        }
        if is_plain {
          self.swap_src_slots(l, cursor, k)
          let next_cursor = cursor + 1
          ln.track_cursor = next_cursor
          if next_cursor > 16 {
            ln.record_confirmed_plain_source(id, next_cursor)
          }
          self.stats_edge_reuses = sat_inc(self.stats_edge_reuses)
          return
        }
      }
    }
  }
  let src = self.nodes[id]
  let slot = src.obs_id.length()
  ln.src_id.push(id)
  ln.src_slot.push(slot)
  match ln.src_proj {
    Some(sp) => sp.push(None)
    None => ()
  }
  src.obs_id.push(l)
  src.obs_slot.push(len)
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
    ln.record_confirmed_plain_source(id, next_cursor)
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
  if !is_node(l) || self.nodes[l].disposed {
    return
  }
  let ln = self.nodes[l]
  let cursor = if ln.running { ln.track_cursor } else { ln.src_id.length() }
  if ln.has_confirmed_plain_source(id, cursor) {
    return
  }
  let len = ln.src_id.length()
  let proj = Some(differs)
  if cursor < len && ln.src_id[cursor] == id {
    match ln.src_proj {
      Some(sp) if sp[cursor] is Some(_) => {
        sp[cursor] = proj
        let src = self.nodes[id]
        let slot = ln.src_slot[cursor]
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
  let slot = src.obs_id.length()
  ln.src_id.push(id)
  ln.src_slot.push(slot)
  sp.push(proj)
  src.obs_id.push(l)
  src.obs_slot.push(len)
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
  for ; n.src_id.length() > keep_len; {
    let src = n.src_id.unsafe_pop()
    let slot = n.src_slot.unsafe_pop()
    match n.src_proj {
      Some(sp) => {
        sp[sp.length() - 1] = None
        ignore(sp.unsafe_pop())
      }
      None => ()
    }
    let s = self.nodes[src]
    if s.obs_id.length() == 0 {
      continue
    }
    let last = s.obs_id.unsafe_pop()
    let last_back = s.obs_slot.unsafe_pop()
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
    if slot < s.obs_id.length() {
      s.obs_id[slot] = last
      s.obs_slot[slot] = last_back
      match s.obs_proj {
        Some(op) => op[slot] = last_proj
        None => ()
      }
      self.nodes[last].src_slot[last_back] = slot
    }
    if s.obs_id.is_empty() {
      s.obs_proj = None
    }
  }
  if keep_len == 0 {
    n.src_proj = None
  }
  n.track_cursor = n.src_id.length()
}

///|
fn Topology::unlink_sources(self : Topology, id : Int32) -> Unit {
  self.truncate_sources(id, 0)
  self.nodes[id].src_seen = None
}

///|
fn Topology::unlink_observers(self : Topology, id : Int32) -> Unit {
  let n = self.nodes[id]
  for ; n.obs_id.length() > 0; {
    let o = n.obs_id.unsafe_pop()
    let mut slot = n.obs_slot.unsafe_pop()
    match n.obs_proj {
      Some(op) => {
        op[op.length() - 1] = None
        ignore(op.unsafe_pop())
      }
      None => ()
    }
    let on = self.nodes[o]
    if on.src_id.length() == 0 {
      continue
    }
    if on.running && slot < on.track_cursor {
      let boundary = on.track_cursor - 1
      on.track_cursor = boundary
      match on.src_seen {
        Some(seen) => seen.remove(id)
        None => ()
      }
      if slot != boundary {
        let b_src = on.src_id[boundary]
        let b_slot = on.src_slot[boundary]
        on.src_id[slot] = b_src
        on.src_slot[slot] = b_slot
        match on.src_proj {
          Some(sp) => sp[slot] = sp[boundary]
          None => ()
        }
        self.nodes[b_src].obs_slot[b_slot] = slot
        slot = boundary
      }
    }
    let last = on.src_id.unsafe_pop()
    let last_back = on.src_slot.unsafe_pop()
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
    if slot < on.src_id.length() {
      on.src_id[slot] = last
      on.src_slot[slot] = last_back
      match on.src_proj {
        Some(sp) => sp[slot] = last_proj
        None => ()
      }
      self.nodes[last].obs_slot[last_back] = slot
    }
    if on.src_id.is_empty() {
      on.src_proj = None
    }
    if !on.running {
      on.track_cursor = on.src_id.length()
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
        let (lid, lgen) = last
        if self.live(lid, lgen) {
          self.nodes[lid].owner_slot = slot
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
  n.handle = false
  n.disposed = true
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
  let entry = (id, gen)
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
  if !is_node(owner) || self.nodes[owner].disposed {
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
  if !is_node(owner) || self.nodes[owner].disposed {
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
        for pair in deferred {
          let (c, gen) = pair
          if self.live(c, gen) {
            let cn = self.nodes[c]
            if !cn.disposed && cn.state != CLEAN {
              if cn.kind == Memo {
                self.queue_update(c)
              } else if cn.is_computation() {
                self.queue_effect(c)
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
  if !is_node(owner) || self.nodes[owner].disposed {
    return
  }
  let p = self.ensure_parking(owner)
  p.guard_id = guard_id
}

///|
/// Return whether `owner` is currently parked.
pub fn Topology::is_parked(self : Topology, owner : Int32) -> Bool {
  if !is_node(owner) || self.nodes[owner].disposed {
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
    let len = cn.obs_id.length()
    if len == 0 {
      continue
    }
    let queued_base = stack.length()
    for i in 0..<len {
      let o = cn.obs_id[i]
      let back_slot = cn.obs_slot[i]
      let on = self.nodes[o]
      if @ReactiveKernel.downstream_should_mark_pending(
          on.state,
          on.disposed,
          on.running && back_slot >= on.track_cursor,
        ) {
        on.state = PENDING
        self.stats_dirtyings = sat_inc(self.stats_dirtyings)
        if on.kind == Memo {
          if !on.lazy_eval {
            self.queue_update(o)
          }
        } else {
          self.queue_effect(o)
        }
        if on.obs_id.length() > 0 {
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
