///|
fn make_named_tree(
  scope : @ReactiveIncr.Scope,
  values : Array[Int32],
) -> (
  @ReactiveIncr.IncrTree[Int32],
  Array[@ReactiveIncr.Art[@ReactiveIncr.IncrTree[Int32]]],
) {
  let leaves : Array[@ReactiveIncr.Art[@ReactiveIncr.IncrTree[Int32]]] = []
  fn build(
    start : Int32,
    end : Int32,
    id : Int32,
  ) -> (@ReactiveIncr.IncrTree[Int32], Int32) {
    if end - start == 1 {
      let cell = scope.cell(@ReactiveIncr.IncrTree::Leaf(values[start]))
      leaves.push(cell)
      (@ReactiveIncr.IncrTree::Art(cell), 0)
    } else {
      let mid = start + (end - start) / 2
      let (l, ll) = build(start, mid, id * 2)
      let (r, rl) = build(mid, end, id * 2 + 1)
      let level = ll.max(rl) + 1
      (
        @ReactiveIncr.IncrTree::Named(
          @ReactiveIncr.name_of_int(id),
          level,
          l,
          r,
        ),
        level,
      )
    }
  }
  (build(0, values.length(), 1).0, leaves)
}

///|
test "UI render_effect subscribes reactively to incremental mergesort viewport" {
  let g = @Reactive.Graph::new()
  let scope = @ReactiveIncr.Scope::new(g)
  let vals = Array::makei(64, i => (64 - i) * 10)
  let (tree, leaves) = make_named_tree(scope, vals)
  let sorter = @ReactiveIncr.mergesort_list_of_tree(scope)
  let sorted_art = sorter.named(@ReactiveIncr.name_of_string("sorted"), tree)
  let viewport : Ref[Array[Int32]] = Ref([])
  let effect_runs = Ref(0)
  let (ui_owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        effect_runs.val += 1
        viewport.val = sorted_art.force().to_array(limit=5)
      }),
    )
  })
  assert_eq(effect_runs.val, 1)
  assert_eq(viewport.val, [10, 20, 30, 40, 50])
  leaves[0].set(Leaf(5))
  assert_eq(effect_runs.val, 2)
  assert_eq(viewport.val, [5, 10, 20, 30, 40])
  let evals_before = g.stats().evaluations
  leaves[1].set(Leaf(625))
  assert_eq(viewport.val, [5, 10, 20, 30, 40])
  assert_true(g.stats().evaluations - evals_before < 20L)
  ui_owner.dispose()
  scope.dispose()
}

///|
test "owner-scoped disposal recycles all slots without affecting sibling state" {
  let g = @Reactive.Graph::new()
  let sibling = g.signal(100)
  let sibling_out = Ref(0)
  let (app_owner, _) = g.root(() => {
    ignore(g.render_effect(() => sibling_out.val = sibling.get() * 2))
  })
  let baseline_slots = g.topology().slots().0
  let (page_owner, _) = g.root(() => {
    let scope = @ReactiveIncr.Scope::new(g)
    let fib = @ReactiveIncr.MemoTable::recursive(scope, (memo, n : Int32) => {
      if n < 2 {
        n
      } else {
        memo.call(n - 1) + memo.call(n - 2)
      }
    })
    assert_eq(fib.call(15), 610)
    assert_true(g.topology().slots().0 > baseline_slots)
  })
  page_owner.dispose()
  assert_eq(g.topology().slots().0, baseline_slots)
  ignore(sibling.set(250))
  assert_eq(sibling_out.val, 500)
  app_owner.dispose()
}

///|
test "MemoTable sweep_unobserved, max_entries, force_map, namespaces, and intern" {
  let g = @Reactive.Graph::new()
  let scope = @ReactiveIncr.Scope::new(g)
  let table = @ReactiveIncr.MemoTable::new(
    scope,
    (x : Int32) => x * x,
    max_entries=32,
  )
  for i in 0..<200 {
    assert_eq(table.call(i), i * i)
  }
  assert_true(table.len() <= 33)
  let evicted = table.sweep_unobserved()
  assert_true(evicted > 0)
  assert_eq(table.len(), 0)

  let rec = scope.cell(("Ada", 20))
  let runs = Ref(0)
  let greet = scope.thunk(() => {
    runs.val += 1
    "Hi " + rec.force_map(r => r.0)
  })
  assert_eq(greet.force(), "Hi Ada")
  rec.set(("Ada", 21))
  assert_eq(greet.force(), "Hi Ada")
  assert_eq(runs.val, 1)
  rec.set(("Grace", 21))
  assert_eq(greet.force(), "Hi Grace")
  assert_eq(runs.val, 2)

  let dbl = @ReactiveIncr.MemoTable::new(scope, (x : Int32) => x * 2)
  let key = @ReactiveIncr.name_of_string("k")
  let a = scope.ns(@ReactiveIncr.name_of_string("left"), () => {
    dbl.named(key, 10)
  })
  let b = scope.ns(@ReactiveIncr.name_of_string("right"), () => {
    dbl.named(key, 20)
  })
  assert_true(a != b)
  assert_eq(a.force(), 20)
  assert_eq(b.force(), 40)

  let cells : @ReactiveIncr.CellTable[String] = @ReactiveIncr.CellTable::new(
    scope,
  )
  let c1 = cells.intern("hello")
  let c2 = cells.intern("hello")
  assert_eq(c1, c2)
  assert_eq(c1.node_id(), None)
  scope.dispose()
}

///|
test "differential oracle: monoid_of_tree & mergesort_list_of_tree match plain array across 150 edits" {
  let n = 64
  let oracle : Array[Int32] = Array::makei(n, i => (i * 37 + 11) % 10007)
  let scope = @ReactiveIncr.Scope::standalone()
  let (tree, leaves) = make_named_tree(scope, oracle)
  let sum_tbl = @ReactiveIncr.monoid_of_tree(scope, 0, x => x, (a, b) => a + b)
  let sort_tbl = @ReactiveIncr.mergesort_list_of_tree(scope)
  let sum_art = sum_tbl.named(@ReactiveIncr.name_of_string("sum"), tree)
  let sort_art = sort_tbl.named(@ReactiveIncr.name_of_string("sort"), tree)
  for step in 0..<150 {
    let idx = (step * 97 + 13) % n
    let val = (step * 53 + 7) % 10007
    oracle[idx] = val
    leaves[idx].set(Leaf(val))
    let mut expected_sum = 0
    for v in oracle {
      expected_sum += v
    }
    assert_eq(sum_art.force(), expected_sum)
    let expected_sorted = oracle.copy()
    expected_sorted.sort()
    let got_prefix = sort_art.force().to_array(limit=16)
    let exp_prefix : Array[Int32] = []
    for i in 0..<16 {
      exp_prefix.push(expected_sorted[i])
    }
    assert_eq(got_prefix, exp_prefix)
    if step % 15 == 0 {
      assert_eq(sort_art.force().to_array(), expected_sorted)
    }
  }
  scope.dispose()
}

///|
test "lazy list map/filter, tree_of_list, allocation effect, and R1 recursive sweep" {
  let scope = @ReactiveIncr.Scope::standalone()
  let chunk_size = 8
  let chunks = 8
  let vals : Array[Array[Int32]] = Array::makei(chunks, c => {
    Array::makei(chunk_size, j => c * chunk_size + j)
  })
  let cells : Array[@ReactiveIncr.Art[@ReactiveIncr.IncrList[Int32]]] = Array::make(
    chunks,
    scope.put(@ReactiveIncr.IncrList::Nil),
  )
  let mut tail : @ReactiveIncr.IncrList[Int32] = Nil
  for c = chunks - 1; c >= 0; c = c - 1 {
    let mut seg = tail
    for j = chunk_size - 1; j >= 0; j = j - 1 {
      seg = Cons(vals[c][j], seg)
    }
    let cell = scope.cell(seg)
    cells[c] = cell
    tail = Named(@ReactiveIncr.name_of_int(c), Art(cell))
  }
  let map_runs = Ref(0)
  let mapper = @ReactiveIncr.list_map_lazy(scope, (x : Int32) => {
    map_runs.val += 1
    x * 10
  })
  let mapped = mapper.named(@ReactiveIncr.name_of_string("map"), tail)
  assert_eq(mapped.force().to_array(limit=8), [0, 10, 20, 30, 40, 50, 60, 70])
  assert_eq(map_runs.val, 8)

  let filterer = @ReactiveIncr.list_filter_lazy(scope, (x : Int32) => x % 2 == 0)
  let filtered = filterer.named(@ReactiveIncr.name_of_string("filter"), tail)
  let got_even = filtered.force().to_array()
  assert_eq(got_even.length(), 32)
  assert_eq(got_even[0], 0)
  assert_eq(got_even[31], 62)

  let seq_tree = @ReactiveIncr.tree_of_list(scope)
  let sum_tbl = @ReactiveIncr.monoid_of_tree(scope, 0, x => x, (a, b) => a + b)
  let t = seq_tree.named(@ReactiveIncr.name_of_string("seq"), tail)
  let s = sum_tbl.named(@ReactiveIncr.name_of_string("seq_sum"), t.force())
  assert_eq(s.force(), 64 * 63 / 2)

  let fib = @ReactiveIncr.MemoTable::recursive(
    scope,
    (self, n : Int32) => {
      if n <= 1 {
        n
      } else {
        self.call(n - 1) + self.call(n - 2)
      }
    },
    max_entries=2,
  )
  assert_eq(fib.call(10), 55)
  ignore(fib.sweep_unobserved())
  scope.dispose()
}

///|
test "MemoTable::named evicts unobserved root and namespaced entries under sweep and max_entries" {
  let g = @Reactive.Graph::new()
  let scope = @ReactiveIncr.Scope::new(g)
  let base_slots = g.topology().slots().0
  let tbl = @ReactiveIncr.MemoTable::new(
    scope,
    (x : Int32) => x * 3,
    max_entries=16,
  )
  for i in 0..<50 {
    let a = tbl.named(@ReactiveIncr.name_of_int(i), i)
    assert_eq(a.force(), i * 3)
  }
  assert_true(tbl.len() <= 17)
  scope.ns(@ReactiveIncr.name_of_string("sub"), () => {
    for i in 0..<50 {
      let a = tbl.named(@ReactiveIncr.name_of_int(i), i + 100)
      assert_eq(a.force(), (i + 100) * 3)
    }
  })
  assert_true(tbl.len() <= 17)

  // Keep one nominal entry actively observed while sweeping the rest.
  let pinned_name = @ReactiveIncr.name_of_string("pinned")
  let pinned_art = tbl.named(pinned_name, 7)
  let observed = Ref(0)
  let (obs_owner, _) = g.root(() => {
    ignore(g.render_effect(() => observed.val = pinned_art.force()))
  })
  assert_eq(observed.val, 21)
  let extra_root = tbl.named(@ReactiveIncr.name_of_string("ephemeral"), 10)
  assert_eq(extra_root.force(), 30)
  scope.ns(@ReactiveIncr.name_of_string("sub2"), () => {
    let extra_ns = tbl.named(@ReactiveIncr.name_of_string("ephemeral_ns"), 20)
    assert_eq(extra_ns.force(), 60)
  })
  let evicted1 = tbl.sweep_unobserved()
  assert_true(evicted1 >= 2)
  assert_eq(tbl.len(), 1)
  // Updating the still-observed nominal entry continues to propagate.
  ignore(tbl.named(pinned_name, 9))
  assert_eq(observed.val, 27)

  // Disposing the observer allows the final nominal entry to evict too.
  obs_owner.dispose()
  let evicted2 = tbl.sweep_unobserved()
  assert_eq(evicted2, 1)
  assert_eq(tbl.len(), 0)
  assert_eq(g.topology().slots().0, base_slots)
  scope.dispose()
}

///|
test "repeated child Scope::dispose detaches from parent without cleanup accumulation" {
  let g = @Reactive.Graph::new()
  let (parent, _) = g.root(() => ())
  let baseline_slots = g.topology().slots().0
  for i in 0..<200 {
    let child = g.run_with_owner(parent, () => @ReactiveIncr.Scope::new(g))
    let c = child.cell(i)
    let t = child.thunk(() => c.force() * 2)
    assert_eq(t.force(), i * 2)
    child.dispose()
    assert_true(child.is_disposed())
    assert_eq(g.topology().slots().0, baseline_slots)
  }

  // A still-live child scope must still dispose automatically with its parent.
  let live_child = g.run_with_owner(parent, () => @ReactiveIncr.Scope::new(g))
  let cell = live_child.cell(42)
  assert_eq(cell.force(), 42)
  let disposals_before = g.stats().disposals
  parent.dispose()
  assert_true(live_child.is_disposed())
  assert_eq(g.topology().slots().0, 0)
  // Only parent, live_child.owner, and cell should be disposed (no 200 stale cleanups).
  assert_eq(g.stats().disposals - disposals_before, 3L)
}
