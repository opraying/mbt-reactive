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
      let mid = @ReactiveKernel.midpoint(lo, hi)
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
  self.with_owner(driver_owner => {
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
            let prev_rows = rows_ref.val
            let next_len = next_items.length()
            if !prev_rows.is_empty() && next_len == prev_rows.length() {
              let mut same_order = true
              for i in 0..<next_len {
                if key(next_items[i]) != prev_rows[i].key {
                  same_order = false
                  break
                }
              }
              if same_order {
                let out_rows : Array[Row] = Array(capacity=next_len)
                for i in 0..<next_len {
                  let existing = prev_rows[i]
                  ignore(existing.item.set(next_items[i]))
                  out_rows.push(existing.row)
                }
                let stay = Array::make(next_len, true)
                reconcile_rows(out_rows, stay)
                return
              }
            }
            let dedup_keys : Array[K] = Array(capacity=next_len)
            let dedup_items : Array[T] = Array(capacity=next_len)
            let seen : Map[K, Bool] = Map([])
            for it in next_items {
              let k = key(it)
              if !seen.contains(k) {
                seen[k] = true
                dedup_keys.push(k)
                dedup_items.push(it)
              }
            }
            let n = dedup_keys.length()
            let from = Array::make(n, -1)
            let mut kept_count = 0
            if !prev_rows.is_empty() {
              let old_pos : Map[K, Int32] = Map([])
              for i in 0..<prev_rows.length() {
                let r = prev_rows[i]
                if seen.contains(r.key) {
                  old_pos[r.key] = i
                } else {
                  tear_down_row(r)
                }
              }
              if !old_pos.is_empty() {
                for idx in 0..<n {
                  match old_pos.get(dedup_keys[idx]) {
                    Some(pi) => {
                      from[idx] = pi
                      kept_count += 1
                    }
                    None => ()
                  }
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
              let k = dedup_keys[idx]
              let it = dedup_items[idx]
              let prev_idx = from[idx]
              if prev_idx >= 0 {
                let existing = prev_rows[prev_idx]
                ignore(existing.item.set(it))
                ignore(existing.index.set(idx))
                next_entries.push(existing)
                out_rows.push(existing.row)
              } else {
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
            rows_ref.val = next_entries
            reconcile_rows(out_rows, stay)
          })
        })
      }),
    )
    driver_owner
  })
}
