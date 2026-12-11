///|
/// Unit tests for `ReactiveKernel` verified reactive invariants.

///|
test "state lattice ranks Clean < Check < Dirty" {
  assert_eq(@ReactiveKernel.state_rank(@ReactiveKernel.STATE_CLEAN), 0)
  assert_eq(@ReactiveKernel.state_rank(@ReactiveKernel.STATE_PENDING), 1)
  assert_eq(@ReactiveKernel.state_rank(@ReactiveKernel.STATE_STALE), 2)
  assert_true(
    @ReactiveKernel.lattice_order_check(
      @ReactiveKernel.STATE_CLEAN,
      @ReactiveKernel.STATE_PENDING,
      @ReactiveKernel.STATE_STALE,
    ),
  )
}

///|
test "notify_decision dirties every live state and re-queues stranded STALE" {
  // Fresh Clean memo: queued for update, propagates downstream.
  let fresh = @ReactiveKernel.notify_decision(0, true, false, false, false)
  assert_eq(fresh.next_state, @ReactiveKernel.STATE_STALE)
  assert_true(fresh.queue_update)
  assert_false(fresh.queue_effect)
  assert_true(fresh.propagate)
  // Stranded STALE effect (runaway queue clear): re-queued, no re-propagate.
  let stranded = @ReactiveKernel.notify_decision(1, false, false, false, false)
  assert_eq(stranded.next_state, @ReactiveKernel.STATE_STALE)
  assert_true(stranded.queue_effect)
  assert_false(stranded.queue_update)
  assert_false(stranded.propagate)
  // Pending (Check) memo: confirmed Dirty and queued exactly once by kind.
  let pending = @ReactiveKernel.notify_decision(2, true, false, false, false)
  assert_eq(pending.next_state, @ReactiveKernel.STATE_STALE)
  assert_true(pending.queue_update)
  assert_false(pending.propagate)
  // Lazy memo: becomes Dirty but is pull-only, never queued.
  let lazy_decision = @ReactiveKernel.notify_decision(
    0, true, true, false, false,
  )
  assert_eq(lazy_decision.next_state, @ReactiveKernel.STATE_STALE)
  assert_false(lazy_decision.queue_update)
  assert_false(lazy_decision.queue_effect)
  // Already queued this round: not enqueued again (no duplicate storm).
  let already = @ReactiveKernel.notify_decision(1, true, false, false, true)
  assert_eq(already.next_state, @ReactiveKernel.STATE_STALE)
  assert_false(already.queue_update)
  assert_false(already.queue_effect)
  // Disposed absorbs: state unchanged, never queued, never propagates.
  let dead = @ReactiveKernel.notify_decision(2, false, false, true, false)
  assert_eq(dead.next_state, 2)
  assert_false(dead.queue_update)
  assert_false(dead.queue_effect)
  assert_false(dead.propagate)
}

///|
test "downstream marking and memo cache-hit predicates" {
  assert_true(@ReactiveKernel.downstream_should_mark_pending(0, false, false))
  assert_false(@ReactiveKernel.downstream_should_mark_pending(2, false, false))
  assert_false(@ReactiveKernel.downstream_should_mark_pending(0, true, false))
  assert_false(@ReactiveKernel.downstream_should_mark_pending(0, false, true))
  assert_true(@ReactiveKernel.memo_cache_hit(0, false))
  assert_false(@ReactiveKernel.memo_cache_hit(0, true))
  assert_false(@ReactiveKernel.memo_cache_hit(1, false))
  assert_false(@ReactiveKernel.memo_cache_hit(2, false))
}

///|
test "epoch, counter, generation, and version monotonicity" {
  assert_eq(@ReactiveKernel.counter_sat_inc(41L), 42L)
  assert_eq(
    @ReactiveKernel.counter_sat_inc(@ReactiveKernel.COUNTER_MAX),
    @ReactiveKernel.COUNTER_MAX,
  )
  assert_eq(@ReactiveKernel.epoch_next(7L), 8L)
  assert_true(@ReactiveKernel.can_stamp_epoch(3L, 5L))
  assert_true(@ReactiveKernel.can_stamp_epoch(5L, 5L))
  assert_false(@ReactiveKernel.can_stamp_epoch(6L, 5L))
  assert_eq(@ReactiveKernel.generation_next(1), 2)
  assert_eq(@ReactiveKernel.generation_next(@ReactiveKernel.GEN_MAX), 1)
  assert_eq(@ReactiveKernel.generation_next(0), 1)
  assert_eq(@ReactiveKernel.version_bump(9), 10)
}

///|
test "batch depth counters never underflow and flush only at zero" {
  assert_eq(@ReactiveKernel.depth_inc(0), 1)
  assert_eq(@ReactiveKernel.depth_inc(2), 3)
  assert_eq(@ReactiveKernel.depth_dec_saturating(3), 2)
  assert_eq(@ReactiveKernel.depth_dec_saturating(1), 0)
  assert_eq(@ReactiveKernel.depth_dec_saturating(0), 0)
  assert_true(@ReactiveKernel.should_flush_at_zero(0))
  assert_false(@ReactiveKernel.should_flush_at_zero(1))
}

///|
test "topological ranks, tree levels, and midpoints stay in bounds" {
  assert_eq(@ReactiveKernel.child_rank(0), 1)
  assert_eq(@ReactiveKernel.child_rank(41), 42)
  assert_true(@ReactiveKernel.child_rank_matches_logic(41, 42))
  assert_eq(@ReactiveKernel.tree_level(0), 1)
  assert_true(@ReactiveKernel.tree_level(3) > 3)
  assert_true(@ReactiveKernel.rank_edge_ok(1, 2))
  assert_false(@ReactiveKernel.rank_edge_ok(2, 2))
  assert_false(@ReactiveKernel.rank_edge_ok(3, 2))
  assert_true(@ReactiveKernel.rank_edge_transitive_check(1, 2, 3))
  assert_eq(@ReactiveKernel.midpoint(0, 0), 0)
  assert_eq(@ReactiveKernel.midpoint(5, 5), 5)
  assert_eq(@ReactiveKernel.midpoint(0, 10), 5)
  assert_eq(@ReactiveKernel.midpoint(0, 9), 4)
  assert_eq(@ReactiveKernel.midpoint(3, 10), 6)
}
