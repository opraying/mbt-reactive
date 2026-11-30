///|
test "PathStore tracks per-field and prunes unwatched nodes" {
  let g = @Reactive.Graph::new()
  let base_slots = g.topology().slots().0
  let store = @Reactive.PathStore::new(g)
  let state = Ref(
    @Reactive.PathVal::object([
      ("name", Str("Alice")),
      ("age", Int(30)),
      ("items", Array([Str("a"), Str("b")])),
    ]),
  )
  let name_runs = Ref(0)
  let age_runs = Ref(0)
  let len_runs = Ref(0)
  let item1_runs = Ref(0)
  let (owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        store.track([Field("name")])
        name_runs.val += 1
      }),
    )
    ignore(
      g.render_effect(() => {
        store.track([Field("age")])
        age_runs.val += 1
      }),
    )
    ignore(
      g.render_effect(() => {
        store.track([Field("items"), Len])
        len_runs.val += 1
      }),
    )
    ignore(
      g.render_effect(() => {
        store.track([Field("items"), Index(1)])
        item1_runs.val += 1
      }),
    )
  })
  assert_eq(store.node_count(), 5)
  let next1 = @Reactive.PathVal::object([
    ("name", Str("Alice")),
    ("age", Int(31)),
    ("items", Array([Str("a"), Str("b")])),
  ])
  store.commit(state.val, next1)
  state.val = next1
  assert_eq(name_runs.val, 1)
  assert_eq(age_runs.val, 2)
  assert_eq(len_runs.val, 1)
  assert_eq(item1_runs.val, 1)

  let next2 = @Reactive.PathVal::object([
    ("name", Str("Alice")),
    ("age", Int(31)),
    ("items", Array([Str("a"), Str("b"), Str("c")])),
  ])
  store.commit(state.val, next2)
  state.val = next2
  assert_eq(len_runs.val, 2)
  assert_eq(item1_runs.val, 1)

  owner.dispose()
  let pruned = store.prune()
  assert_eq(pruned, 5)
  assert_eq(store.node_count(), 0)
  store.dispose()
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "longest_increasing_subsequence marks minimal stationary anchors" {
  assert_eq(@Reactive.longest_increasing_subsequence([0, 1, 2, 3]), [
    true, true, true, true,
  ])
  assert_eq(@Reactive.longest_increasing_subsequence([-1, 0, -1, 2, 3]), [
    false, true, false, true, true,
  ])
  assert_eq(@Reactive.longest_increasing_subsequence([3, 0, 1, 2]), [
    false, true, true, true,
  ])
}

///|
test "Graph::reconcile_keyed preserves surviving rows and computes LIS moves" {
  let g = @Reactive.Graph::new()
  let items : @Reactive.Signal[Array[(String, Int32)]] = g.signal([
    ("a", 1),
    ("b", 2),
    ("c", 3),
  ])
  let mounts = Ref(0)
  let unmounts : Array[String] = []
  let last_order : Ref[Array[String]] = Ref([])
  let last_stay : Ref[Array[Bool]] = Ref([])
  let index_updates = Ref(0)
  let owner = g.reconcile_keyed(
    () => items.get()[:],
    key=pair => pair.0,
    mount_row=(item_sig, index_sig) => {
      mounts.val += 1
      let key_name = item_sig.peek().0
      ignore(
        g.render_effect(() => {
          ignore(index_sig.get())
          index_updates.val += 1
        }),
      )
      key_name
    },
    reconcile_rows=(rows, stay) => {
      let names : Array[String] = []
      for r in rows {
        names.push(r)
      }
      let mask : Array[Bool] = []
      for b in stay {
        mask.push(b)
      }
      last_order.val = names
      last_stay.val = mask
    },
    unmount_row=r => unmounts.push(r),
  )
  assert_eq(mounts.val, 3)
  assert_eq(last_order.val, ["a", "b", "c"])

  // Move "c" to front and update "a"'s value: zero remounts, "a" and "b" stay anchored!
  ignore(items.set([("c", 3), ("a", 10), ("b", 2)]))
  assert_eq(mounts.val, 3)
  assert_eq(unmounts, [])
  assert_eq(last_order.val, ["c", "a", "b"])
  assert_eq(last_stay.val, [false, true, true])

  // Remove "b" and append "d": only "d" mounts, only "b" unmounts.
  ignore(items.set([("c", 3), ("a", 10), ("d", 4)]))
  assert_eq(mounts.val, 4)
  assert_eq(unmounts, ["b"])
  assert_eq(last_order.val, ["c", "a", "d"])
  assert_eq(last_stay.val, [true, true, false])

  owner.dispose()
  assert_eq(unmounts, ["b", "d", "a", "c"])
}

///|
test "Graph::set_schedule_hook fires once per batch of signal writes" {
  let g = @Reactive.Graph::new()
  let ticks = Ref(0)
  g.set_schedule_hook(Some(() => ticks.val += 1))
  let a = g.signal(0)
  let b = g.signal(0)
  ignore(a.set(1))
  assert_eq(ticks.val, 1)
  g.batch(() => {
    ignore(a.set(2))
    ignore(b.set(3))
    ignore(a.set(4))
  })
  assert_eq(ticks.val, 2)
  g.set_schedule_hook(None)
  ignore(a.set(5))
  assert_eq(ticks.val, 2)
}
