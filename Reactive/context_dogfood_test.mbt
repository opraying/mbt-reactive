///|
/// Dogfooding benchmark comparing a 500-node multi-panel Studio/Dashboard tree
/// with a nested Dark Popover override using tree-scoped `Context[T]` vs a
/// naive global theme signal.

///|
priv struct StudioTheme {
  palette : Int32
  token : Int32
}

///|
test "dogfood: 500-node Studio/Dashboard tree with Dark Popover override (naive global signal vs tree-scoped Context[T])" {
  let sibling_nodes = 450 // 5 panels (Sidebar, Inspector, Canvas, Timeline, Console) * 90 nodes
  let popover_nodes = 50 // Nested Dark Popover subtree
  let updates = 20 // 15 palette transitions + 5 token-only updates pruned by `same`

  // -------------------------------------------------------------------------
  // BEFORE: Naive global theme signal (any popover override/update wakes all 500 nodes)
  // -------------------------------------------------------------------------
  let g_naive = @Reactive.Graph::new()
  let global_theme : @Reactive.Signal[StudioTheme] = g_naive.signal_with(
    { palette: 0, token: 0, },
    same=(a, b) => a.palette == b.palette && a.token == b.token,
  )
  let global_wakeups = Ref(0)
  let global_sibling_wakeups = Ref(0)
  let global_checksum = Ref(0L)
  let (naive_root, _) = g_naive.root(() => {
    for i in 0..<sibling_nodes {
      ignore(
        g_naive.render_effect(() => {
          let t = global_theme.get()
          global_wakeups.val += 1
          global_sibling_wakeups.val += 1
          global_checksum.val += (t.palette * 31 + i).to_int64()
        }),
      )
    }
    g_naive.with_owner(_ => {
      for i in 0..<popover_nodes {
        ignore(
          g_naive.render_effect(() => {
            let t = global_theme.get()
            global_wakeups.val += 1
            global_checksum.val += (t.palette * 97 + i).to_int64()
          }),
        )
      }
    })
  })
  global_wakeups.val = 0
  global_sibling_wakeups.val = 0

  let ts_global = @bench.monotonic_clock_start()
  for step in 1..<=updates {
    // 15 palette changes, 5 same-palette token tweaks (steps 4, 8, 12, 16, 20)
    let palette = if step % 4 == 0 { (step - 1) % 3 + 1 } else { step % 3 + 1 }
    ignore(global_theme.set({ palette, token: step, }))
  }
  let global_us = @bench.monotonic_clock_end(ts_global)

  // -------------------------------------------------------------------------
  // AFTER: Tree-scoped `Context[StudioTheme]` with custom `same` on `palette`
  // -------------------------------------------------------------------------
  let g_scoped = @Reactive.Graph::new()
  let theme_ctx : @Reactive.Context[StudioTheme] = @Reactive.Context::new(
    () => { palette: 0, token: 0, },
    same=(a, b) => a.palette == b.palette,
  )
  let base_theme = g_scoped.signal_with({ palette: 0, token: 0, }, same=(a, b) => {
    a.palette == b.palette && a.token == b.token
  })
  let popover_theme = g_scoped.signal_with({ palette: 1, token: 0, }, same=(
    a,
    b,
  ) => a.palette == b.palette && a.token == b.token)
  let scoped_sibling_wakeups = Ref(0)
  let scoped_popover_wakeups = Ref(0)
  let memo_evals = Ref(0)
  let scoped_checksum = Ref(0L)
  let popover_owner : Ref[@Reactive.Owner?] = Ref(None)

  let (scoped_root, _) = g_scoped.root(() => {
    assert_true(g_scoped.provide_context(theme_ctx, () => base_theme.get()))
    for i in 0..<sibling_nodes {
      ignore(
        g_scoped.render_effect(() => {
          let t = g_scoped.read_context(theme_ctx)
          scoped_sibling_wakeups.val += 1
          scoped_checksum.val += (t.palette * 31 + i).to_int64()
        }),
      )
    }
    g_scoped.with_owner(pop => {
      popover_owner.val = Some(pop)
      assert_true(
        g_scoped.provide_context(theme_ctx, () => {
          memo_evals.val += 1
          popover_theme.get()
        }),
      )
      for i in 0..<popover_nodes {
        ignore(
          g_scoped.render_effect(() => {
            let t = g_scoped.read_context(theme_ctx)
            scoped_popover_wakeups.val += 1
            scoped_checksum.val += (t.palette * 97 + i).to_int64()
          }),
        )
      }
    })
  })

  // Reset counters after initial mount.
  scoped_sibling_wakeups.val = 0
  scoped_popover_wakeups.val = 0
  memo_evals.val = 0

  let ts_scoped = @bench.monotonic_clock_start()
  for step in 1..<=updates {
    let palette = if step % 4 == 0 { (step - 1) % 3 + 1 } else { step % 3 + 1 }
    ignore(popover_theme.set({ palette, token: step, }))
  }
  let scoped_us = @bench.monotonic_clock_end(ts_scoped)

  println(
    "dogfood_context_500_tree: global_wakeups=\{global_wakeups.val} global_sibling_wakeups=\{global_sibling_wakeups.val} global_us=\{global_us} | scoped_sibling_wakeups=\{scoped_sibling_wakeups.val} scoped_popover_wakeups=\{scoped_popover_wakeups.val} memo_evals=\{memo_evals.val} scoped_us=\{scoped_us}",
  )

  assert_eq(global_wakeups.val, 10000)
  assert_eq(global_sibling_wakeups.val, 9000)
  assert_eq(scoped_sibling_wakeups.val, 0)
  assert_eq(memo_evals.val, 20)
  assert_eq(scoped_popover_wakeups.val, 750)
  assert_true(global_checksum.val != 0L && scoped_checksum.val != 0L)

  popover_owner.val.unwrap().dispose()
  assert_eq(theme_ctx.active_providers(), 1)
  naive_root.dispose()
  scoped_root.dispose()
  assert_eq(theme_ctx.active_providers(), 0)
}
