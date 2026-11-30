/// - **Overlay**: higher-order — Headless keyed reactive list reconciler and O(N log N) Longest Increasing Subsequence (LIS) helper for DOM and retained native UI hosts.

///|
/// Compute a boolean mask marking the longest strictly increasing subsequence
/// of kept old indices (`from[i] >= 0`). Rows marked `true` can remain anchored
/// in place while only rows marked `false` need to be inserted or moved.
/// Runs in O(N) when already in increasing order and O(N log N) in general.
pub fn longest_increasing_subsequence(from : ArrayView[Int32]) -> Array[Bool] {
  let n = from.length()
  let stay = Array::make(n, false)
  let mut last_seen = -1
  let mut strictly_inc = true
  for i in 0..<n {
    let v = from[i]
    if v >= 0 {
      if v <= last_seen {
        strictly_inc = false
        break
      }
      last_seen = v
    }
  }
  if strictly_inc {
    for i in 0..<n {
      if from[i] >= 0 {
        stay[i] = true
      }
    }
    return stay
  }
  let tails : Array[Int32] = []
  let prev = Array::make(n, -1)
  for i in 0..<n {
    let v = from[i]
    if v < 0 {
      continue
    }
    let mut lo = 0
    let mut hi = tails.length()
    while lo < hi {
      let mid = (lo + hi) / 2
      if from[tails[mid]] < v {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    if lo > 0 {
      prev[i] = tails[lo - 1]
    }
    if lo == tails.length() {
      tails.push(i)
    } else {
      tails[lo] = i
    }
  }
  if tails.length() > 0 {
    let mut k = tails[tails.length() - 1]
    while k >= 0 {
      stay[k] = true
      k = prev[k]
    }
  }
  stay
}

///|
priv struct KeyedEntry[T, K, Row] {
  key : K
  owner : Owner
  item : Signal[T]
  index : Signal[Int32]
  row : Row
}

///|
/// Headless keyed reactive list driver for DOM and native retained UI hosts.
///
/// Tracks `items()`, deduplicates keys preserving first occurrence, reuses
/// surviving row scopes by updating their per-row `item` and `index` signals in
/// place without remounting, disposes removed row `Owner`s (invoking `unmount_row`),
/// and passes `(final_rows, stay_mask)` computed via `longest_increasing_subsequence`
/// to `reconcile_rows` inside a single glitch-free batch.
pub fn[T : Eq, K : Eq + Hash, Row] Graph::reconcile_keyed(
  self : Graph,
  items : () -> ArrayView[T],
  key~ : (T) -> K,
  mount_row~ : (ReadSignal[T], ReadSignal[Int32]) -> Row,
  reconcile_rows~ : (ArrayView[Row], ArrayView[Bool]) -> Unit,
  unmount_row? : (Row) -> Unit,
) -> Owner {
  let parent_owner = self.current_owner()
  let rows_ref : Ref[Array[KeyedEntry[T, K, Row]]] = Ref([])
  let tear_down_row = (entry : KeyedEntry[T, K, Row]) => {
    match unmount_row {
      Some(cb) => cb(entry.row)
      None => ()
    }
    entry.owner.dispose()
  }
  let (driver_owner, _) = self.root(() => {
    self.on_cleanup(() => {
      let rows = rows_ref.val
      rows_ref.val = []
      for i = rows.length() - 1; i >= 0; i = i - 1 {
        tear_down_row(rows[i])
      }
    })
    ignore(
      self.render_effect(() => {
        let next_items = items()
        self.untrack(() => {
          self.batch(() => {
            let dedup : Array[(K, T)] = []
            let seen : Map[K, Bool] = Map([])
            for it in next_items {
              let k = key(it)
              if !seen.contains(k) {
                seen[k] = true
                dedup.push((k, it))
              }
            }
            let prev_rows = rows_ref.val
            let old_map : Map[K, KeyedEntry[T, K, Row]] = Map([])
            let old_pos : Map[K, Int32] = Map([])
            for i in 0..<prev_rows.length() {
              let r = prev_rows[i]
              if seen.contains(r.key) {
                old_map[r.key] = r
                old_pos[r.key] = i
              } else {
                tear_down_row(r)
              }
            }
            let n = dedup.length()
            let from = Array::make(n, -1)
            let mut kept_count = 0
            if old_map.length() > 0 {
              for idx in 0..<n {
                match old_pos.get(dedup[idx].0) {
                  Some(pi) => {
                    from[idx] = pi
                    kept_count += 1
                  }
                  None => ()
                }
              }
            }
            let stay : Array[Bool] = if kept_count > 0 {
              longest_increasing_subsequence(from)
            } else {
              Array::make(n, false)
            }
            let next_entries : Array[KeyedEntry[T, K, Row]] = Array(capacity=n)
            let out_rows : Array[Row] = Array(capacity=n)
            for idx in 0..<n {
              let (k, it) = dedup[idx]
              match old_map.get(k) {
                Some(existing) => {
                  ignore(existing.item.set(it))
                  ignore(existing.index.set(idx))
                  next_entries.push(existing)
                  out_rows.push(existing.row)
                }
                None => {
                  let make_row = () => {
                    self.root(() => {
                      let item_sig = self.signal(it)
                      let index_sig = self.signal(idx)
                      let r = mount_row(
                        item_sig.read_only(),
                        index_sig.read_only(),
                      )
                      (item_sig, index_sig, r)
                    })
                  }
                  let (row_owner, (item_sig, index_sig, row)) = match
                    parent_owner {
                    Some(po) => self.run_with_owner(po, make_row)
                    None => make_row()
                  }
                  next_entries.push({
                    key: k,
                    owner: row_owner,
                    item: item_sig,
                    index: index_sig,
                    row,
                  })
                  out_rows.push(row)
                }
              }
            }
            rows_ref.val = next_entries
            reconcile_rows(out_rows, stay)
          })
        })
      }),
    )
  })
  if self.has_owner() {
    self.on_cleanup(() => driver_owner.dispose())
  }
  driver_owner
}
