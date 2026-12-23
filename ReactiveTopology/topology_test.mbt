///|
test "diamond topology runs each memo once per write" {
  let t = @ReactiveTopology.Topology::new()
  let a = t.signal_node()
  let a_val = Ref(1)
  let b_val = Ref(0)
  let c_val = Ref(0)
  let d_val = Ref(0)
  let d_runs = Ref(0)
  let b = t.memo_node(() => {
    t.read(a)
    let next = a_val.val + 1
    if next == b_val.val {
      Same
    } else {
      b_val.val = next
      Changed
    }
  })
  let c = t.memo_node(() => {
    t.read(a)
    let next = a_val.val * 2
    if next == c_val.val {
      Same
    } else {
      c_val.val = next
      Changed
    }
  })
  let d = t.memo_node(() => {
    t.read(b)
    t.read(c)
    d_runs.val += 1
    let next = b_val.val + c_val.val
    if next == d_val.val {
      Same
    } else {
      d_val.val = next
      Changed
    }
  })
  let seen : Array[Int32] = []
  ignore(
    t.effect_node(@ReactiveTopology.Effect, () => {
      t.read(d)
      seen.push(d_val.val)
      Same
    }),
  )
  a_val.val = 2
  t.notify(a)
  a_val.val = 3
  t.notify(a)
  assert_eq(seen, [4, 7, 10])
  assert_eq(d_runs.val, 3)
  t.drop_handle(a)
}

///|
test "handles free signals and reuse slots with new generations" {
  let t = @ReactiveTopology.Topology::new()
  let a = t.signal_node()
  let gen = t.generation(a)
  t.drop_handle(a)
  assert_false(t.live(a, gen))
  let b = t.signal_node()
  assert_eq(b, a)
  assert_true(t.live(b, t.generation(b)))
  assert_true(t.generation(b) != gen)
  t.drop_handle(b)
}

///|
test "computation release hook runs LIFO once on dispose" {
  let t = @ReactiveTopology.Topology::new()
  let released : Array[String] = []
  let (root, _) = t.with_root(() => {
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => Same, on_release=() => {
        released.push("effect")
      }),
    )
    ignore(
      t.memo_node(() => Changed, handle=true, on_release=() => {
        released.push("memo")
      }),
    )
  })
  assert_eq(released, [])
  t.dispose_owner(root)
  assert_eq(released, ["memo", "effect"])
}

///|
test "parking defers effects and park guard runs before parked children" {
  let t = @ReactiveTopology.Topology::new()
  let src = t.signal_node()
  let len_sig = t.signal_node()
  let len_val = Ref(5)
  let runs = Ref(0)
  let log : Array[String] = []
  let cell_ref = Ref(@ReactiveTopology.NONE)
  let guard_id = t.effect_node(@ReactiveTopology.Effect, () => {
    t.read(len_sig)
    log.push("guard:\{len_val.val}")
    if cell_ref.val >= 0 {
      if len_val.val < 3 {
        t.park(cell_ref.val)
      } else {
        t.unpark(cell_ref.val)
      }
    }
    Same
  })
  let (cell, _) = t.with_root(() => {
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => {
        t.read(src)
        runs.val += 1
        log.push("cell:\{runs.val}")
        Same
      }),
    )
  })
  cell_ref.val = cell
  t.set_park_guard(cell, guard_id)
  log.clear()
  t.batch(() => {
    t.notify(src)
    len_val.val = 2
    t.notify(len_sig)
  })
  assert_eq(log, ["guard:2"])
  assert_true(t.is_parked(cell))
  assert_eq(t.parked_count(), 1)
  t.batch(() => {
    len_val.val = 10
    t.notify(len_sig)
  })
  assert_eq(log, ["guard:2", "guard:10", "cell:2"])
  assert_false(t.is_parked(cell))
  t.dispose_owner(cell)
  t.dispose_owner(guard_id)
  t.drop_handle(src)
  t.drop_handle(len_sig)
}

///|
test "schedule hook coalesces multiple notifications inside one batch" {
  let t = @ReactiveTopology.Topology::new()
  let ticks = Ref(0)
  let stop = t.on_schedule(() => ticks.val += 1)
  t.trigger_schedule()
  assert_eq(ticks.val, 1)
  t.batch(() => {
    t.trigger_schedule()
    t.trigger_schedule()
    t.trigger_schedule()
  })
  assert_eq(ticks.val, 2)
  stop()
  t.trigger_schedule()
  assert_eq(ticks.val, 2)
}

///|
test "each schedule hook lives until it is stopped" {
  let t = @ReactiveTopology.Topology::new()
  let log : Array[String] = []
  let stop_a = t.on_schedule(() => log.push("a"))
  let stop_b : Ref[() -> Unit] = Ref(() => ())
  stop_b.val = t.on_schedule(() => {
    log.push("b")
    (stop_b.val)()
  })
  let stop_c = t.on_schedule(() => log.push("c"))
  t.trigger_schedule()
  assert_eq(log, ["a", "b", "c"])
  t.batch(() => t.trigger_schedule())
  assert_eq(log, ["a", "b", "c", "a", "c"])
  stop_c()
  stop_c()
  t.trigger_schedule()
  assert_eq(log, ["a", "b", "c", "a", "c", "a"])
  stop_a()
  t.trigger_schedule()
  assert_eq(log.length(), 6)
}

///|
test "runaway loop guard triggers and resets across separate rounds" {
  let t = @ReactiveTopology.Topology::new()
  let a = t.signal_node()
  ignore(
    t.effect_node(@ReactiveTopology.Effect, () => {
      t.read(a)
      t.notify(a)
      Same
    }),
  )
  assert_true(t.take_runaway())
  t.drop_handle(a)
}

///|
test "with_owned_scope disposes child scopes when parent disposes" {
  let t = @ReactiveTopology.Topology::new()
  let cleaned = Ref(false)
  let (parent, _) = t.with_root(() => {
    t.with_owned_scope(_ => ignore(t.on_cleanup(() => cleaned.val = true)))
  })
  assert_false(cleaned.val)
  t.dispose_owner(parent)
  assert_true(cleaned.val)
}

///|
test "disposed owner with_owner and provide_frame never leak frames" {
  let t = @ReactiveTopology.Topology::new()
  let (owner, _) = t.with_root(() => ())
  t.dispose_owner(owner)
  let released = Ref(0)
  let cleanup_ran = Ref(0)
  let slots_before = t.slots().0
  let ok1 = t.with_owner(owner, () => {
    let provided = t.provide_frame(7, 100, () => released.val += 1)
    let attached = t.on_cleanup(() => cleanup_ran.val += 1)
    assert_false(attached)
    ignore(t.owned_signal_node())
    provided
  })
  assert_false(ok1)
  assert_eq(released.val, 1)
  assert_eq(cleanup_ran.val, 1)
  assert_eq(t.slots().0, slots_before)
  assert_true(t.context_of(owner) is None)

  let prev = t.set_owner(owner)
  let ok2 = t.provide_frame(7, 101, () => released.val += 1)
  ignore(t.set_owner(prev))
  assert_false(ok2)
  assert_eq(released.val, 2)
  assert_true(t.context_of(owner) is None)
}

///|
test "src_seen map reuses across reruns with >16 sources" {
  let t = @ReactiveTopology.Topology::new()
  let sigs = Array::makei(24, _ => t.signal_node())
  let vals = Array::makei(24, i => i)
  let wide = Ref(true)
  let sum = Ref(0)
  let (root, _) = t.with_root(() => {
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => {
        let count = if wide.val { 24 } else { 4 }
        let mut acc = 0
        for i in 0..<count {
          t.read(sigs[i])
          t.read(sigs[i])
          acc += vals[i]
        }
        sum.val = acc
        Same
      }),
    )
  })
  assert_eq(sum.val, 24 * 23 / 2)
  vals[20] = 100
  t.notify(sigs[20])
  assert_eq(sum.val, 24 * 23 / 2 + 80)
  wide.val = false
  vals[0] = 10
  t.notify(sigs[0])
  assert_eq(sum.val, 16)
  wide.val = true
  vals[1] = 11
  t.notify(sigs[1])
  assert_eq(sum.val, 24 * 23 / 2 + 80 + 10 + 10)
  t.dispose_owner(root)
  for s in sigs {
    t.drop_handle(s)
  }
}

///|
test "nested runaway in run_updates clears queues in place without clobbering outer effects" {
  let t = @ReactiveTopology.Topology::new()
  let a = t.signal_node()
  let b = t.signal_node()
  let armed = Ref(false)
  let b_runs = Ref(0)
  let (root, _) = t.with_root(() => {
    ignore(
      t.memo_node(() => {
        t.read(a)
        if armed.val {
          t.notify(a)
        }
        Same
      }),
    )
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => {
        t.read(b)
        b_runs.val += 1
        Same
      }),
    )
  })
  let ticks = Ref(0)
  let stop = t.on_schedule(() => ticks.val += 1)
  t.run_updates(true, () => {
    armed.val = true
    t.notify(a)
    assert_eq(ticks.val, 0)
    t.trigger_schedule()
    assert_eq(ticks.val, 0)
  })
  assert_eq(ticks.val, 1)
  assert_true(t.take_runaway())
  armed.val = false
  let before = b_runs.val
  t.notify(b)
  assert_eq(b_runs.val, before + 1)
  stop()
  t.dispose_owner(root)
  t.drop_handle(a)
  t.drop_handle(b)
}

///|
test "eager and lazy memos recover downstream effects after Failed" {
  let t = @ReactiveTopology.Topology::new()
  let src = t.signal_node()
  let v = Ref(1)
  let eager_val = Ref(0)
  let lazy_val = Ref(0)
  let seen_eager : Array[Int32] = []
  let seen_lazy : Array[Int32] = []
  let (root, _) = t.with_root(() => {
    let em = t.memo_node(() => {
      t.read(src)
      if v.val == 2 {
        Failed(Failure("boom-eager"))
      } else {
        eager_val.val = v.val * 10
        Changed
      }
    })
    let lm = t.lazy_memo_node(() => {
      t.read(src)
      if v.val == 2 {
        Failed(Failure("boom-lazy"))
      } else {
        lazy_val.val = v.val * 100
        Changed
      }
    })
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => {
        t.read(em)
        seen_eager.push(eager_val.val)
        Same
      }),
    )
    ignore(
      t.effect_node(@ReactiveTopology.Effect, () => {
        t.read(lm)
        seen_lazy.push(lazy_val.val)
        Same
      }),
    )
  })
  assert_eq(seen_eager, [10])
  assert_eq(seen_lazy, [100])

  // Source hits error state -> memo fails, failures recorded
  v.val = 2
  t.notify(src)
  assert_true(t.take_failures().length() >= 1)

  // Source recovers -> both eager and lazy memos MUST recompute and wake downstream effects!
  v.val = 3
  t.notify(src)
  assert_eq(t.take_failures().length(), 0)
  assert_eq(seen_eager[seen_eager.length() - 1], 30)
  assert_eq(seen_lazy[seen_lazy.length() - 1], 300)

  t.dispose_owner(root)
  t.drop_handle(src)
}

///|
test "memo failure: look_upstream does not spuriously retry failed memo when sibling source changes" {
  let t = @ReactiveTopology.Topology::new()
  let s0 = t.signal_node()
  let s1 = t.signal_node()
  let v0 = Ref(1)
  let v1 = Ref(0)
  let m1_evals = Ref(0)
  let m1_val = Ref(0)
  let m0_val = Ref(0)
  let m2_val = Ref(0)

  let (root, _) = t.with_root(() => {
    let m0 = t.memo_node(() => {
      t.read(s0)
      // Constant for odd values so we can trigger PENDING -> look_upstream on m2
      let next = if v0.val < 10 { 2 } else { v0.val }
      if next != m0_val.val {
        m0_val.val = next
        Changed
      } else {
        Same
      }
    })
    let m1 = t.memo_node(() => {
      t.read(s1)
      m1_evals.val += 1
      if v1.val == 0 {
        Failed(Failure("m1 boom"))
      } else {
        m1_val.val = v1.val * 10
        Changed
      }
    })
    ignore(
      t.memo_node(() => {
        t.read(m0)
        t.read(m1)
        let next = m0_val.val + m1_val.val
        if next != m2_val.val {
          m2_val.val = next
          Changed
        } else {
          Same
        }
      }),
    )
  })
  ignore(t.take_failures())
  let evals_after_init = m1_evals.val

  // Mutate s0 so m0 recomputes with Same -> m2 enters PENDING and calls look_upstream.
  // Because m1's source s1 did NOT change, look_upstream must NOT retry m1.
  v0.val = 3
  t.notify(s0)
  assert_eq(m1_evals.val, evals_after_init)

  // Mutate s1 to recover m1 -> m1 recomputes and m2 updates.
  v1.val = 5
  t.notify(s1)
  assert_eq(m1_evals.val, evals_after_init + 1)
  assert_eq(m2_val.val, 52)

  t.dispose_owner(root)
  t.drop_handle(s0)
  t.drop_handle(s1)
}

///|
test "runaway-cleared effects recover on next notify (stranded STALE re-queued)" {
  let t = @ReactiveTopology.Topology::new()
  let a = t.signal_node()
  let val = Ref(0)
  let armed = Ref(true)
  let last_seen = Ref(-1)
  ignore(
    t.effect_node(@ReactiveTopology.Effect, () => {
      t.read(a)
      last_seen.val = val.val
      if armed.val {
        t.notify(a)
      }
      Same
    }),
  )
  assert_true(t.take_runaway())
  armed.val = false
  val.val = 9999
  t.notify(a)
  assert_eq(last_seen.val, 9999)
  t.drop_handle(a)
}
