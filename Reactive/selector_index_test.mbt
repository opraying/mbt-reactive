///|
test "SelectorIndex 1000-item selection switch triggers at most 2 recomputations in O(1)" {
  let g = @Reactive.Graph::new()
  let idx = g.selector_index(0)
  let wakes = Ref(0)
  let row_states = Array::make(1000, false)
  let owners : Array[@Reactive.Owner] = Array(capacity=1000)
  for row_id in 0..<1000 {
    let rid = row_id
    owners.push(
      g.render_effect(() => {
        row_states[rid] = idx.is_selected(rid)
        wakes.val += 1
      }),
    )
  }
  assert_eq(wakes.val, 1000)
  assert_eq(idx.bucket_count(), 1000)
  assert_true(row_states[0])
  assert_false(row_states[42])

  // Switch 0 -> 42: must recompute ONLY 2 rows (0 and 42) with 0 projection prunes.
  wakes.val = 0
  let evals_before = g.stats().evaluations
  let prunes_before = g.stats().projection_prunes
  assert_true(idx.set(42))
  assert_eq(wakes.val, 2)
  assert_true(g.stats().evaluations - evals_before <= 2L)
  assert_eq(g.stats().projection_prunes - prunes_before, 0L)
  assert_false(row_states[0])
  assert_true(row_states[42])

  // No-op switch 42 -> 42: 0 recomputations.
  wakes.val = 0
  assert_false(idx.set(42))
  assert_eq(wakes.val, 0)

  // Switch 42 -> 999: exactly 2 recomputations.
  wakes.val = 0
  assert_true(idx.set(999))
  assert_eq(wakes.val, 2)
  assert_false(row_states[42])
  assert_true(row_states[999])

  // Switch 999 -> 5000 (unsubscribed key): only 1 recomputation (key 999).
  wakes.val = 0
  assert_true(idx.set(5000))
  assert_eq(wakes.val, 1)
  assert_false(row_states[999])

  // Disposing all row owners must reclaim every key bucket cleanly.
  for o in owners {
    o.dispose()
  }
  assert_eq(idx.bucket_count(), 0)
  idx.dispose()
}

///|
test "SelectorIndex mirrors Signal and ReadSignal and handles nullable keys" {
  let g = @Reactive.Graph::new()
  let hits : Array[String] = []
  let (owner, (selected, idx)) = g.root(() => {
    let selected : @Reactive.Signal[Int32?] = g.signal(None)
    let idx = selected.selector_index()
    ignore(
      g.render_effect(() => {
        if idx.is_selected(Some(1)) {
          hits.push("on:1")
        } else {
          hits.push("off:1")
        }
      }),
    )
    ignore(
      g.render_effect(() => {
        if idx.is_selected(Some(2)) {
          hits.push("on:2")
        } else {
          hits.push("off:2")
        }
      }),
    )
    (selected, idx)
  })
  hits.clear()
  ignore(selected.set(Some(1)))
  assert_eq(hits, ["on:1"])
  hits.clear()
  ignore(selected.set(Some(2)))
  assert_eq(hits, ["off:1", "on:2"])
  hits.clear()
  ignore(selected.set(None))
  assert_eq(hits, ["off:2"])
  assert_eq(idx.peek(), None)
  owner.dispose()
}

///|
test "SelectorIndex shared key bucket refcounts multiple subscribers cleanly" {
  let g = @Reactive.Graph::new()
  let baseline_slots = g.topology().slots().0
  let runs_a = Ref(0)
  let runs_b = Ref(0)
  let (root_owner, (idx, eff_a, eff_b)) = g.root(() => {
    let idx = g.selector_index("alpha")
    let eff_a = g.render_effect(() => {
      ignore(idx.is_selected("alpha"))
      runs_a.val += 1
    })
    let eff_b = g.render_effect(() => {
      ignore(idx.is_selected("alpha"))
      runs_b.val += 1
    })
    (idx, eff_a, eff_b)
  })
  assert_eq(idx.bucket_count(), 1)
  runs_a.val = 0
  runs_b.val = 0
  ignore(idx.set("beta"))
  assert_eq(runs_a.val, 1)
  assert_eq(runs_b.val, 1)
  eff_a.dispose()
  assert_eq(idx.bucket_count(), 1)
  eff_b.dispose()
  assert_eq(idx.bucket_count(), 0)
  root_owner.dispose()
  assert_eq(g.topology().slots().0, baseline_slots)
}
