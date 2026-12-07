///|
#derive(Eq, Debug)
struct ProjItem {
  id : Int32
  score : Int32
  active : Bool
}

///|
test "ProjectedList::filter maintains projection incrementally on single-item mutations" {
  let g = @Reactive.Graph::new()
  let initial = Array::makei(200, i => {
    id: i,
    score: i * 10,
    active: i % 2 == 0,
  })
  let proj = @ReactiveIncr.ProjectedList::filter(g, initial, predicate=it => {
    it.active
  })
  assert_eq(proj.peek_len(), 100)
  assert_eq(proj.stats().rebuild_count, 1L)
  proj.reset_stats()

  let effect_runs = Ref(0)
  let eff = g.render_effect(() => {
    ignore(proj.len())
    effect_runs.val += 1
  })
  assert_eq(effect_runs.val, 1)

  let emitted : Array[Array[@ReactiveIncr.ProjectionChange[ProjItem]]] = []
  let unsub = proj.subscribe(changes => emitted.push(changes.to_owned()))

  // 1. Insert excluded item -> 0 downstream notifications, 1 predicate eval, 0 rebuilds.
  let c1 = proj.insert(5, { id: 900, score: 1, active: false, })
  assert_eq(c1.length(), 0)
  assert_eq(effect_runs.val, 1)
  assert_eq(proj.stats().predicate_evals, 1L)
  assert_eq(proj.stats().rebuild_count, 0L)

  // 2. Insert included item at source index 2 (after source 0, before source 2) -> out index 1.
  let item_in : ProjItem = { id: 901, score: 2, active: true, }
  let c2 = proj.insert(2, item_in)
  assert_eq(c2, [@ReactiveIncr.Inserted(1, item_in)])
  assert_eq(effect_runs.val, 2)
  assert_eq(proj.peek_len(), 101)
  assert_eq(proj.peek_get(1), Some(item_in))
  assert_eq(proj.stats().predicate_evals, 2L)
  assert_eq(proj.stats().rebuild_count, 0L)

  // 3. Update excluded item while staying excluded -> 0 downstream notifications.
  let c3 = proj.update(1, { id: 1, score: 99, active: false, })
  assert_eq(c3.length(), 0)
  assert_eq(effect_runs.val, 2)

  // 4. Update excluded item -> becomes included -> Inserted at out index 1.
  let became_in : ProjItem = { id: 1, score: 99, active: true, }
  let c4 = proj.update(1, became_in)
  assert_eq(c4, [@ReactiveIncr.Inserted(1, became_in)])
  assert_eq(effect_runs.val, 3)
  assert_eq(proj.peek_len(), 102)

  // 5. Update included item -> stays included -> in-place Updated at out index 1.
  let updated_in : ProjItem = { id: 1, score: 100, active: true, }
  let c5 = proj.update(1, updated_in)
  assert_eq(c5, [@ReactiveIncr.Updated(1, updated_in)])
  assert_eq(effect_runs.val, 4)

  // 6. Update included item -> becomes excluded -> Removed at out index 1.
  let c6 = proj.update(1, { id: 1, score: 100, active: false, })
  assert_eq(c6, [@ReactiveIncr.Removed(1)])
  assert_eq(effect_runs.val, 5)
  assert_eq(proj.peek_len(), 101)

  // 7. Remove included item at source index 2 -> Removed at out index 1.
  let c7 = proj.remove(2)
  assert_eq(c7, [@ReactiveIncr.Removed(1)])
  assert_eq(effect_runs.val, 6)
  assert_eq(proj.peek_len(), 100)
  assert_eq(proj.stats().rebuild_count, 0L)
  assert_eq(emitted.length(), 5)

  unsub()
  eff.dispose()
}

///|
test "ProjectedList::sort_by maintains stable order incrementally without full resort" {
  let g = @Reactive.Graph::new()
  // 200 items with repeated keys (score = (200 - i) % 25) to verify stable tie-breaking.
  let initial = Array::makei(200, i => {
    id: i,
    score: (200 - i) % 25,
    active: true,
  })
  let proj = @ReactiveIncr.ProjectedList::sort_by(g, initial, key=it => it.score)
  assert_eq(proj.stats().rebuild_count, 1L)
  proj.reset_stats()

  // Verify initial sorted order and stability (equal scores ordered by ascending id).
  let mut prev_score = -1
  let mut prev_id = -1
  for it in proj.peek_items() {
    assert_true(
      it.score > prev_score || (it.score == prev_score && it.id > prev_id),
    )
    prev_score = it.score
    prev_id = it.id
  }

  // Single-item insert with minimum key (-10) -> must land at out index 0 with 1 key eval.
  let min_item : ProjItem = { id: 1000, score: -10, active: true, }
  let c1 = proj.push(min_item)
  assert_eq(c1, [@ReactiveIncr.Inserted(0, min_item)])
  assert_eq(proj.peek_get(0), Some(min_item))
  assert_eq(proj.stats().key_evals, 1L)
  assert_eq(proj.stats().rebuild_count, 0L)

  // Single-item update with SAME sort key -> zero-move Updated at out index 0.
  let min_same_key : ProjItem = { id: 1001, score: -10, active: false, }
  let c2 = proj.update(200, min_same_key)
  assert_eq(c2, [@ReactiveIncr.Updated(0, min_same_key)])
  assert_eq(proj.stats().key_evals, 2L)
  assert_eq(proj.stats().rebuild_count, 0L)

  // Single-item update with maximum sort key (9999) -> Moved from 0 to 200.
  let max_item : ProjItem = { id: 1001, score: 9999, active: false, }
  let c3 = proj.update(200, max_item)
  assert_eq(c3, [@ReactiveIncr.Moved(0, 200, max_item)])
  assert_eq(proj.peek_get(200), Some(max_item))
  assert_eq(proj.stats().key_evals, 3L)
  assert_eq(proj.stats().rebuild_count, 0L)

  // Remove the item -> Removed at 200.
  let c4 = proj.remove(200)
  assert_eq(c4, [@ReactiveIncr.Removed(200)])
  assert_eq(proj.peek_len(), 200)
  assert_eq(proj.stats().rebuild_count, 0L)
}

///|
test "ProjectedList::filter_sort_by supports viewport window, predicate switch, and NaN fallback" {
  let g = @Reactive.Graph::new()
  let proj = @ReactiveIncr.ProjectedList::filter_sort_by(
    g,
    [(1, 30.0, true), (2, 10.0, false), (3, 20.0, true), (4, 15.0, true)],
    predicate=t => t.2,
    key=t => t.1,
    is_valid_key=k => !k.is_nan(),
  )
  assert_eq(proj.window(0, 2), [(4, 15.0, true), (3, 20.0, true)])
  proj.reset_stats()

  // Activate item 2 (score 10.0) -> becomes first element incrementally.
  let c = proj.apply(@ReactiveIncr.Update(1, (2, 10.0, true)))
  assert_eq(c, [@ReactiveIncr.Inserted(0, (2, 10.0, true))])
  assert_eq(proj.window(0, 2), [(2, 10.0, true), (4, 15.0, true)])
  assert_eq(proj.stats().rebuild_count, 0L)

  // NaN key triggers safe rebuild fallback instead of corrupting binary search.
  let nan = 0.0 / 0.0
  let c_nan = proj.push((5, nan, true))
  assert_eq(c_nan, [@ReactiveIncr.Reset])
  assert_eq(proj.stats().rebuild_count, 1L)
  assert_eq(proj.peek_len(), 5)

  // Switching predicate triggers rebuild.
  ignore(proj.set_predicate(Some(t => t.0 % 2 == 0)))
  assert_eq(proj.peek_len(), 2)
  assert_eq(proj.stats().rebuild_count, 2L)
}
