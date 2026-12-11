///|
/// Tests for tree-scoped `Context[T]`, `CausalRing` / `CauseId`, and
/// `with_strict_read_guard` / `untracked_batch`.

///|
test "Context[T]: 1000-node tree nested override triggers 0 sibling wakeups and 1 memo eval per update across 100 consumers" {
  let g = @Reactive.Graph::new()
  // Custom `same`: changes only when `val / 10` (the bucket) changes.
  let ctx : @Reactive.Context[Int32] = @Reactive.Context::new(() => -1, same=(
    a,
    b,
  ) => a / 10 == b / 10)
  assert_eq(g.read_context(ctx), -1)

  let root_src = g.signal(10)
  let inner_src = g.signal(20)
  let outer_evals = Ref(0)
  let inner_evals = Ref(0)
  let sibling_wakeups = Ref(0)
  let inner_wakeups = Ref(0)
  let inner_last_sum = Ref(0)

  let inner_owner_ref : Ref[@Reactive.Owner?] = Ref(None)
  let (root, _) = g.root(() => {
    assert_true(
      g.provide_context(ctx, () => {
        outer_evals.val += 1
        root_src.get()
      }),
    )

    // 900 sibling consumer nodes (450 memos + 450 render_effects = 900 reactive nodes).
    for i in 0..<450 {
      let m = g.memo(() => g.read_context(ctx) + i)
      ignore(
        g.render_effect(() => {
          ignore(m.get())
          sibling_wakeups.val += 1
        }),
      )
    }

    // Nested subtree with its own `Context[T]` override and 100 consumers.
    g.with_owner(sub => {
      inner_owner_ref.val = Some(sub)
      assert_true(
        g.provide_context(ctx, () => {
          inner_evals.val += 1
          inner_src.get()
        }),
      )
      for _ in 0..<100 {
        ignore(
          g.render_effect(() => {
            inner_last_sum.val += g.read_context(ctx)
            inner_wakeups.val += 1
          }),
        )
      }
    })
  })

  // Initial mount: 900 sibling nodes + 100 inner consumers = 1,000 consumer/subtree nodes.
  assert_eq(outer_evals.val, 1)
  assert_eq(inner_evals.val, 1)
  assert_eq(sibling_wakeups.val, 450)
  assert_eq(inner_wakeups.val, 100)
  assert_eq(inner_last_sum.val, 2000)
  assert_eq(ctx.active_providers(), 2)

  // Reset wakeup counters after initial mount.
  sibling_wakeups.val = 0
  inner_wakeups.val = 0
  outer_evals.val = 0
  inner_evals.val = 0

  // 1) Update inner_src within same `same` bucket (20 -> 25, both / 10 == 2):
  //    Provider memo evaluates ONCE, prunes via `same`, 0 consumer wakeups, 0 sibling wakeups!
  assert_true(inner_src.set(25))
  assert_eq(inner_evals.val, 1)
  assert_eq(outer_evals.val, 0)
  assert_eq(inner_wakeups.val, 0)
  assert_eq(sibling_wakeups.val, 0)

  // 2) Update inner_src across `same` bucket (25 -> 30):
  //    Provider memo evaluates ONCE across 100 consumers; 0 sibling wakeups!
  inner_evals.val = 0
  inner_last_sum.val = 0
  assert_true(inner_src.set(30))
  assert_eq(inner_evals.val, 1)
  assert_eq(outer_evals.val, 0)
  assert_eq(inner_wakeups.val, 100)
  assert_eq(inner_last_sum.val, 3000)
  assert_eq(sibling_wakeups.val, 0)

  // 3) Multiple batched updates to inner_src: still evaluates provider memo ONCE!
  inner_evals.val = 0
  inner_wakeups.val = 0
  inner_last_sum.val = 0
  g.batch(() => {
    ignore(inner_src.set(41))
    ignore(inner_src.set(42))
    ignore(inner_src.set(49))
  })
  assert_eq(inner_evals.val, 1)
  assert_eq(inner_wakeups.val, 100)
  assert_eq(inner_last_sum.val, 4900)
  assert_eq(sibling_wakeups.val, 0)

  // 4) Update outer root_src (10 -> 50): sibling subtree updates, inner subtree sees 0 wakeups!
  inner_wakeups.val = 0
  inner_evals.val = 0
  assert_true(root_src.set(50))
  assert_eq(outer_evals.val, 1)
  assert_eq(sibling_wakeups.val, 450)
  assert_eq(inner_evals.val, 0)
  assert_eq(inner_wakeups.val, 0)

  // 5) Disposing nested override owner frees its provider slot with 0 sibling wakeups.
  sibling_wakeups.val = 0
  inner_owner_ref.val.unwrap().dispose()
  assert_eq(sibling_wakeups.val, 0)
  assert_eq(ctx.active_providers(), 1)
  assert_eq(ctx.free_slot_count(), 1)

  root.dispose()
  assert_eq(ctx.active_providers(), 0)
}

///|
test "Context[T]: Owner::dispose() frees provider slots and topology nodes with 0 leaks" {
  let g = @Reactive.Graph::new()
  let ctx : @Reactive.Context[String] = @Reactive.Context::new_eq(() => "none")
  let baseline_slots = g.topology().slots().0

  // Nested override reading outer context must not self-cycle.
  let seen = Ref("")
  let (root, _) = g.root(() => {
    let base = g.signal("base")
    assert_true(g.provide_context(ctx, () => base.get()))
    assert_eq(ctx.active_providers(), 1)
    assert_eq(ctx.slot_capacity(), 1)

    g.with_owner(child1 => {
      assert_true(g.provide_context(ctx, () => g.read_context(ctx) + "+c1"))
      assert_eq(ctx.active_providers(), 2)
      assert_eq(ctx.slot_capacity(), 2)
      seen.val = g.peek_context(ctx)
      child1.dispose()
    })
    // Disposing child1 freed slot 2 immediately.
    assert_eq(ctx.active_providers(), 1)
    assert_eq(ctx.free_slot_count(), 1)
    assert_eq(ctx.slot_capacity(), 2)

    // Mounting another child provider reuses the freed slot (capacity stays 2).
    g.with_owner(child2 => {
      assert_true(g.provide_context_value(ctx, "c2"))
      assert_eq(ctx.active_providers(), 2)
      assert_eq(ctx.free_slot_count(), 0)
      assert_eq(ctx.slot_capacity(), 2)
      assert_eq(g.peek_context(ctx), "c2")
      child2.dispose()
    })
    assert_eq(ctx.active_providers(), 1)
    assert_eq(ctx.free_slot_count(), 1)
  })
  assert_eq(seen.val, "base+c1")

  root.dispose()
  assert_eq(ctx.active_providers(), 0)
  assert_eq(ctx.free_slot_count(), 2)
  assert_eq(ctx.slot_capacity(), 2)
  assert_eq(g.topology().slots().0, baseline_slots)

  // Providing without a live owner safely returns false and allocates 0 slots.
  assert_false(g.provide_context_value(ctx, "orphan"))
  assert_eq(ctx.active_providers(), 0)
  assert_eq(g.read_context(ctx), "none")
}

///|
test "CausalRing: 0 entries when disabled; links root facts across frames when enabled" {
  let g = @Reactive.Graph::new()
  let sig_a = g.signal(0)
  let sig_b = g.signal(0)

  // Disabled by default -> 0 entries, CauseId::none(), zero overhead.
  assert_false(g.causal_ring().is_enabled())
  assert_false(g.record_fact(Input, label="ignored").is_valid())
  assert_false(g.record_consequence(StateChange, label="ignored").is_valid())
  ignore(sig_a.set(1))
  ignore(g.advance_causal_frame())
  assert_eq(g.causal_ring().len(), 0)
  assert_eq(g.causal_ring().total_recorded(), 0L)
  assert_eq(g.causal_ring().entries(), [])

  // Enable causal tracing on the graph.
  g.enable_causal(capacity=32)
  assert_true(g.causal_ring().is_enabled())

  // Wire an effect that writes sig_b when sig_a changes.
  let (owner, _) = g.root(() => {
    ignore(
      g.effect(() => {
        let v = sig_a.get()
        if v > 0 {
          ignore(sig_b.set(v * 10))
        }
      }),
    )
  })
  g.causal_ring().clear()

  // Frame 1: Input root fact -> batch signal write -> effect state change -> CommandIssued.
  let frame1 = g.advance_causal_frame()
  let (root_id, cmd_id) = g.with_fact(Input, label="submit_btn", root => {
    g.batch(() => ignore(sig_a.set(2)))
    let cmd = g.record_consequence(CommandIssued, label="rpc_save")
    (root, cmd)
  })
  assert_true(root_id.is_valid())
  assert_true(cmd_id.is_valid())

  // Frame 2: CommandResult resumes with `cmd_id`, triggering another StateChange + CommandInterrupted.
  let frame2 = g.advance_causal_frame()
  let interrupted_id = g.with_cause(cmd_id, () => {
    let res = g.record_fact(CommandResult, label="rpc_ok")
    g.with_cause(res, () => {
      ignore(sig_b.set(99))
      g.record_consequence(CommandInterrupted, label="superseded")
    })
  })

  // Also record an unrelated root fact in Frame 2 (External).
  let ext_id = g.record_root_fact(External, label="ws_ping")
  assert_eq(g.causal_ring().root_of(ext_id), ext_id)
  assert_eq(g.causal_ring().root_of(interrupted_id), root_id)

  let root_entries = g.causal_ring().entries_for_root(root_id)
  // Expect: Input(f1), StateChange sig_a(f1), StateChange sig_b(f1), CommandIssued(f1),
  //         CommandResult(f2), StateChange sig_b(f2), CommandInterrupted(f2)
  assert_eq(root_entries.length(), 7)
  assert_eq(root_entries[0].frame, frame1)
  assert_eq(root_entries[0].kind, @Reactive.Fact(Input))
  assert_eq(root_entries[1].kind, @Reactive.Consequence(StateChange))
  assert_eq(root_entries[2].kind, @Reactive.Consequence(StateChange))
  assert_eq(root_entries[3].kind, @Reactive.Consequence(CommandIssued))
  assert_eq(root_entries[4].frame, frame2)
  assert_eq(root_entries[4].kind, @Reactive.Fact(CommandResult))
  assert_eq(root_entries[4].parent, cmd_id)
  assert_eq(root_entries[5].kind, @Reactive.Consequence(StateChange))
  assert_eq(root_entries[6].kind, @Reactive.Consequence(CommandInterrupted))
  for e in root_entries {
    assert_eq(e.root, root_id)
  }

  let chain = g.causal_ring().chain(interrupted_id)
  assert_eq(chain.length(), 4)
  assert_eq(chain[0].cause, root_id)
  assert_eq(chain[1].cause, cmd_id)
  assert_eq(chain[2].kind, @Reactive.Fact(CommandResult))
  assert_eq(chain[3].cause, interrupted_id)

  // Disable again -> subsequent mutations record 0 new entries.
  let prev_total = g.causal_ring().total_recorded()
  g.disable_causal()
  ignore(sig_a.set(3))
  assert_eq(g.causal_ring().total_recorded(), prev_total)
  owner.dispose()
}

///|
test "CausalRing: bounded ring wraparound evicts oldest entries cleanly" {
  let ring = @Reactive.CausalRing::new(capacity=3, enabled=true)
  let f1 = ring.record_root_fact(Subscription, label="s1")
  let f2 = ring.record_root_fact(Lifecycle, label="s2")
  let c1 = ring.record_consequence(StateChange, label="c1", cause=f1)
  let c2 = ring.record_consequence(CommandIssued, label="c2", cause=f2)
  let c3 = ring.record_consequence(CommandInterrupted, label="c3", cause=f2)
  assert_eq(ring.len(), 3)
  assert_eq(ring.total_recorded(), 5L)
  assert_eq(ring.dropped_count(), 2L)
  let retained = ring.entries()
  assert_eq(retained.length(), 3)
  assert_eq(retained[0].cause, c1)
  assert_eq(retained[1].cause, c2)
  assert_eq(retained[2].cause, c3)
  assert_eq(retained[1].root, f2)
  assert_eq(retained[2].root, f2)
}

///|
test "strict read guard catches bare .get() in view-build scope and stays silent in untracked_batch & observers" {
  let g = @Reactive.Graph::new()
  let sig = g.signal(10)
  let memo = g.memo(() => sig.get() * 2)
  let lazy_m = g.lazy_memo(() => sig.get() + 5)
  let ro = sig.read_only()
  let sel = g.selector_index("a")
  let ctx : @Reactive.Context[Int32] = @Reactive.Context::new_eq(() => 0)
  let store = @Reactive.PathStore::new(g)
  let path_node = store.node([@Reactive.Field("title")])

  let callback_hits : Array[@Reactive.UntrackedRead] = []
  let (root, _) = g.root(() => {
    assert_true(g.provide_context(ctx, () => sig.get() + 1))

    g.with_strict_read_guard(
      () => {
        // 1) Tracked reads inside observers & intentional .peek() stay 100% silent.
        let tracked_m = g.memo(() => sig.get() + memo.get() + lazy_m.get())
        let eff = g.render_effect(() => {
          ignore(tracked_m.get())
          ignore(ro.get())
          ignore(sel.is_selected("a"))
          ignore(g.read_context(ctx))
          path_node.track()
        })
        ignore(sig.peek())
        ignore(memo.peek())
        ignore(lazy_m.peek())
        ignore(ro.peek())
        ignore(sel.peek())
        ignore(sel.peek_selected("a"))
        ignore(g.peek_context(ctx))
        assert_eq(g.untracked_read_count(), 0)

        // 2) Reads inside untracked_batch (and untrack) stay 100% silent.
        let snap = g.untracked_batch(() => {
          sig.get() + memo.get() + lazy_m.get() + ro.get() + g.read_context(ctx)
        })
        assert_true(snap > 0)
        ignore(g.untrack(() => sel.get()))
        assert_eq(g.untracked_read_count(), 0)

        // 3) Bare .get() / .select() / .track() in view-build scope (no listener) ARE caught.
        ignore(sig.get())
        ignore(memo.get())
        ignore(lazy_m.get())
        ignore(ro.get())
        ignore(sig.select(v => v + 1))
        ignore(sel.get())
        ignore(sel.is_selected("b"))
        ignore(g.read_context(ctx))
        path_node.track()
        eff.dispose()
      },
      on_violation=hit => callback_hits.push(hit),
    )
  })

  let violations = g.take_untracked_reads()
  assert_eq(violations.length(), 9)
  assert_eq(callback_hits.length(), 9)
  assert_eq(violations[0].kind, "Signal::get")
  assert_eq(violations[1].kind, "Memo::get")
  assert_eq(violations[2].kind, "LazyMemo::get")
  assert_eq(violations[3].kind, "Signal::get")
  assert_eq(violations[4].kind, "Signal::select")
  assert_eq(violations[5].kind, "SelectorIndex::get")
  assert_eq(violations[6].kind, "SelectorIndex::is_selected")
  assert_eq(violations[7].kind, "Memo::get")
  assert_eq(violations[8].kind, "PathNode::track")
  assert_eq(g.untracked_read_count(), 0)

  // Outside with_strict_read_guard, bare .get() works normally with 0 diagnostics.
  ignore(sig.get())
  assert_eq(g.untracked_read_count(), 0)

  store.dispose()
  root.dispose()
}

///|
test "Context[T]: default_fn without same and Context::as_read projection" {
  let g = @Reactive.Graph::new()
  let ctx : @Reactive.Context[(String, Int32)] = @Reactive.Context::new(() => {
    ("default", 0)
  })
  assert_eq(ctx.get(graph=g), ("default", 0))
  assert_eq(ctx.peek(graph=g), ("default", 0))
  assert_true(ctx.computed(graph=g) is None)

  let sig = g.signal(("a", 1))
  let seen : Array[String] = []
  let (root, _) = g.root(() => {
    assert_true(ctx.provide(() => sig.get(), graph=g))
    assert_true(ctx.computed(graph=g) is Some(_))
    let ro = ctx.as_read(graph=g)
    ignore(
      g.render_effect(() => {
        seen.push(ro.select(p => p.0))
      }),
    )
  })
  assert_eq(seen, ["a"])
  // `ro.select` prunes identical first field even though Context has no `same`.
  assert_true(sig.set(("a", 2)))
  assert_eq(seen, ["a"])
  assert_true(sig.set(("b", 2)))
  assert_eq(seen, ["a", "b"])
  root.dispose()
}

///|
test "panic with_strict_read_guard abort_on_violation=true aborts on bare .get()" {
  let g = @Reactive.Graph::new()
  let sig = g.signal(42)
  g.with_strict_read_guard(() => ignore(sig.get()), abort_on_violation=true)
}
