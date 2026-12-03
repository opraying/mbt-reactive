///|
#derive(Debug)
suberror TestBoom {
  Boom(String)
}

///|
test "version returns 0.1.1" {
  assert_eq(@Reactive.version(), "0.1.1")
}

///|
test "signals drive memos and effects glitch-free" {
  let g = @Reactive.Graph::new()
  let seen : Array[Int32] = []
  let (owner, (count, doubled)) = g.root(() => {
    let count = g.signal(1)
    let doubled = g.memo(() => count.get() * 2)
    ignore(g.effect(() => seen.push(doubled.get())))
    (count, doubled)
  })
  ignore(count.set(2))
  ignore(count.set(2))
  ignore(count.update(n => n + 1))
  assert_eq(seen, [2, 4, 6])
  assert_eq(doubled.peek(), Some(6))
  owner.dispose()
}

///|
test "diamond runs each memo once and renders before user effects" {
  let g = @Reactive.Graph::new()
  let a = g.signal(1)
  let d_runs = Ref(0)
  let b = g.memo(() => a.get() + 1)
  let c = g.memo(() => a.get() * 2)
  let d = g.memo(() => {
    d_runs.val += 1
    b.get() + c.get()
  })
  let order : Array[String] = []
  ignore(g.effect(() => order.push("user:\{d.get()}")))
  ignore(g.render_effect(() => order.push("render:\{d.get()}")))
  order.clear()
  ignore(a.set(2))
  ignore(a.set(3))
  assert_eq(order, ["render:7", "user:7", "render:10", "user:10"])
  assert_eq(d_runs.val, 3)
}

///|
test "signals without equality notify every write" {
  let g = @Reactive.Graph::new()
  let runs = Ref(0)
  let ticks = g.signal_with((), same=(_, _) => false)
  ignore(
    g.effect(() => {
      ticks.get()
      runs.val += 1
    }),
  )
  ignore(ticks.set(()))
  assert_eq(runs.val, 2)
}

///|
test "Signal::new allocates unowned so it survives enclosing owner disposal" {
  let g = @Reactive.Graph::default_graph()
  let (owner, sig) = g.root(() => @Reactive.Signal::new(10))
  assert_eq(sig.get(), 10)
  owner.dispose()
  // Standalone Signal::new must remain 100% live after the transient owner disposes.
  assert_true(sig.is_live())
  assert_true(sig.set(42))
  assert_eq(sig.get(), 42)
}

///|
test "Signal::subscribe notifies imperative listeners and unsubscribes cleanly" {
  let g = @Reactive.Graph::new()
  let sig = g.signal(0)
  let seen : Array[Int32] = []
  let cancel = sig.subscribe(v => seen.push(v))
  ignore(sig.set(1))
  ignore(sig.set(1))
  ignore(sig.set(2))
  cancel()
  cancel()
  ignore(sig.set(3))
  assert_eq(seen, [1, 2])
}

///|
test "ReadSignal unifies Signal, Memo, LazyMemo, and constants with select" {
  let g = @Reactive.Graph::new()
  let pair = g.signal(("Ada", 20))
  let ro = pair.read_only()
  let age_memo = g.memo(() => pair.get().1 + 1).as_read()
  let lazy_ro = g.lazy_memo(() => pair.get().0 + "!").as_read()
  let constant = @Reactive.ReadSignal::constant(99)
  let name_wakes = Ref(0)
  let eff = g.render_effect(() => {
    ignore(ro.select(p => p.0))
    name_wakes.val += 1
  })
  assert_eq(name_wakes.val, 1)
  assert_eq(age_memo.get(), 21)
  assert_eq(lazy_ro.get(), "Ada!")
  assert_eq(constant.get(), 99)
  ignore(pair.set(("Ada", 25)))
  assert_eq(name_wakes.val, 1)
  assert_eq(age_memo.get(), 26)
  ignore(pair.set(("Grace", 25)))
  assert_eq(name_wakes.val, 2)
  assert_eq(lazy_ro.get(), "Grace!")
  eff.dispose()
}

///|
test "owner disposal, with_owner child scopes, and context release" {
  let g = @Reactive.Graph::new()
  let key : @Reactive.ContextKey[String] = @Reactive.ContextKey::new(
    default="fallback",
  )
  let cleaned : Array[String] = []
  let found = Ref("")
  let (root, _) = g.root(() => {
    ignore(g.provide(key, "outer"))
    g.with_owner(_ => {
      found.val = g.use_context(key).unwrap()
      g.on_cleanup(() => cleaned.push("child"))
    })
    g.on_cleanup(() => cleaned.push("root"))
  })
  assert_eq(found.val, "outer")
  assert_eq(g.use_context(key), Some("fallback"))
  root.dispose()
  assert_eq(cleaned, ["child", "root"])
}

///|
test "panic reading a disposed owned signal" {
  let g = @Reactive.Graph::new()
  let (owner, count) = g.root(() => g.signal(0))
  owner.dispose()
  ignore(count.get())
}

///|
test "fallible try_effect and try_render_effect report failures and continue" {
  let g = @Reactive.Graph::new()
  let a = g.signal(0)
  let log : Array[String] = []
  let (owner, _) = g.root(() => {
    ignore(
      g.try_render_effect(() => {
        if a.get() == 1 {
          raise Boom("boom")
        }
        log.push("ok:\{a.get()}")
      }),
    )
    ignore(g.render_effect(() => log.push("other:\{a.get()}")))
  })
  ignore(a.set(1))
  let fails = g.take_failures()
  assert_eq(fails.length(), 1)
  guard fails[0].1 is Boom(msg) else { fail("expected Boom") }
  assert_eq(msg, "boom")
  ignore(a.set(2))
  assert_eq(log, ["ok:0", "other:0", "other:1", "ok:2", "other:2"])
  owner.dispose()
}

///|
test "Owner::park and unpark freeze and resume subtrees" {
  let g = @Reactive.Graph::new()
  let src = g.signal(1)
  let runs = Ref(0)
  let (owner, m) = g.root(() => {
    let m = g.memo(() => src.get() * 10)
    ignore(
      g.render_effect(() => {
        ignore(m.get())
        runs.val += 1
      }),
    )
    m
  })
  assert_eq(runs.val, 1)
  owner.park()
  assert_true(owner.is_parked())
  ignore(src.set(2))
  ignore(src.set(3))
  assert_eq(runs.val, 1)
  assert_eq(m.get(), 10)
  owner.unpark()
  assert_false(owner.is_parked())
  assert_eq(runs.val, 2)
  assert_eq(m.get(), 30)
  owner.dispose()
}

///|
test "LazyMemo skips unobserved work, short-circuits obsolete branches, and cuts cycles" {
  let g = @Reactive.Graph::new()
  let use_div = g.signal(true)
  let denom = g.signal(2)
  let div_runs = Ref(0)
  let hidden_runs = Ref(0)
  let hidden = g.lazy_memo(() => {
    hidden_runs.val += 1
    denom.get() * 10
  })
  let cond_memo = g.lazy_memo(() => use_div.get())
  let div_memo = g.lazy_memo(() => {
    div_runs.val += 1
    100 / denom.get()
  })
  let out = g.lazy_memo(() => if cond_memo.get() { div_memo.get() } else { -1 })
  assert_eq(out.get(), 50)
  assert_eq(div_runs.val, 1)
  assert_eq(hidden_runs.val, 0)
  g.batch(() => {
    ignore(use_div.set(false))
    ignore(denom.set(0))
  })
  assert_eq(out.get(), -1)
  assert_eq(div_runs.val, 1)
  assert_eq(hidden_runs.val, 0)
  assert_eq(hidden.get(), 0)
  assert_eq(hidden_runs.val, 1)

  let cell : Ref[@Reactive.LazyMemo[Int32]?] = Ref(None)
  let cyc = g.lazy_memo(() => {
    let self_val = cell.val.unwrap().get_cycle(Some(7))
    self_val + 1
  })
  cell.val = Some(cyc)
  assert_eq(cyc.get(), 8)
  assert_eq(cyc.get(), 8)
}

///|
test "non-consecutive edge reuse, projection pruning, and error-polymorphic batch" {
  let g = @Reactive.Graph::new()
  let a = g.signal(1)
  let b = g.signal(2)
  let c = g.signal(3)
  let sum = Ref(0)
  let (owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        sum.val = a.get() + b.get() + c.get() + a.get() + b.get() + c.get()
      }),
    )
  })
  let allocs_before = g.stats().edge_allocs
  for i in 1..<=20 {
    ignore(a.set(i + 1))
  }
  assert_eq(g.stats().edge_allocs, allocs_before)

  let rec = g.signal(("Ada", 1))
  let name_runs = Ref(0)
  let (p_owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        ignore(rec.select(r => r.0))
        name_runs.val += 1
      }),
    )
  })
  ignore(rec.set(("Ada", 2)))
  ignore(rec.set(("Ada", 3)))
  assert_eq(name_runs.val, 1)
  ignore(rec.set(("Grace", 3)))
  assert_eq(name_runs.val, 2)

  let mut caught = false
  g.batch(() => {
    ignore(a.set(99))
    raise Boom("abort")
  }) catch {
    Boom(_) => caught = true
  }
  assert_true(caught)
  assert_false(g.topology().in_round())
  p_owner.dispose()
  owner.dispose()
}

///|
priv struct TestRng {
  mut state : UInt64
}

///|
fn TestRng::next(self : TestRng) -> Int32 {
  self.state = self.state * 6364136223846793005UL + 1442695040888963407UL
  ((self.state >> 33) & 0x7fffffffUL).to_int()
}

///|
test "differential oracle fuzz: 500 random rounds match naive recomputation" {
  let rng : TestRng = { state: 0x20261125UL, }
  let g = @Reactive.Graph::new()
  let raw : Array[(Int32, Int32)] = Array::makei(8, i => (i % 3, i * 7 + 1))
  let sigs : Array[@Reactive.Signal[(Int32, Int32)]] = Array::makei(8, i => {
    g.signal(raw[i])
  })
  let m0 = g.memo(() => sigs[0].select(p => p.0) + sigs[1].get().1)
  let m1 = g.lazy_memo(() => {
    if sigs[2].select(p => p.0) == 0 {
      sigs[3].get().1 * 2
    } else {
      sigs[4].select(p => p.1) + sigs[5].get().0
    }
  })
  let m2 = g.lazy_memo(() => {
    let k = sigs[6].get().0
    if k == 0 {
      m0.get() + m1.get()
    } else if k == 1 {
      m1.get() - sigs[7].select(p => p.0)
    } else {
      m0.select(v => v % 7) + sigs[7].get().1
    }
  })
  let m3 = g.memo(() => m2.get() * 3 + sigs[0].get().1)
  let eff_val = Ref(0)
  let (owner, _) = g.root(() => {
    ignore(g.render_effect(() => eff_val.val = m3.get()))
  })
  let oracle = () => {
    let o_m0 = raw[0].0 + raw[1].1
    let o_m1 = if raw[2].0 == 0 { raw[3].1 * 2 } else { raw[4].1 + raw[5].0 }
    let o_m2 = if raw[6].0 == 0 {
      o_m0 + o_m1
    } else if raw[6].0 == 1 {
      o_m1 - raw[7].0
    } else {
      o_m0 % 7 + raw[7].1
    }
    let o_m3 = o_m2 * 3 + raw[0].1
    (o_m0, o_m1, o_m2, o_m3)
  }
  for _ in 0..<500 {
    let batch_size = 1 + rng.next() % 4
    g.batch(() => {
      for _ in 0..<batch_size {
        let idx = rng.next() % 8
        let next_tag = rng.next() % 3
        let next_payload = rng.next() % 50
        raw[idx] = (next_tag, next_payload)
        ignore(sigs[idx].set(raw[idx]))
      }
      if rng.next() % 3 == 0 {
        let (_, _, exp2, _) = oracle()
        assert_eq(m2.get(), exp2)
      }
    })
    let (exp0, exp1, exp2, exp3) = oracle()
    assert_eq(m0.get(), exp0)
    assert_eq(m1.get(), exp1)
    assert_eq(m2.get(), exp2)
    assert_eq(m3.get(), exp3)
    assert_eq(eff_val.val, exp3)
  }
  owner.dispose()
}

///|
test "R1: owned detach, zombie child, wave-2 user effect order, and deep chain" {
  let g = @Reactive.Graph::new()
  let (parent_owner, _) = g.root(() => {
    let s = g.signal(1)
    g.topology().dispose_owner(s.id())
  })
  let unrelated_runs = Ref(0)
  let src = g.signal(10)
  let (other_owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        ignore(src.get())
        unrelated_runs.val += 1
      }),
    )
  })
  parent_owner.dispose()
  ignore(src.set(20))
  assert_eq(unrelated_runs.val, 2)
  other_owner.dispose()

  let cond = g.signal(true)
  let data : @Reactive.Signal[Int32?] = g.signal(Some(42))
  let zombie_hit = Ref(false)
  let (z_owner, _) = g.root(() => {
    g.batch(() => {
      ignore(
        g.render_effect(() => {
          if cond.get() {
            let m = g.memo(() => {
              match data.get() {
                Some(v) => v
                None => {
                  zombie_hit.val = true
                  -1
                }
              }
            })
            ignore(m.get())
          }
        }),
      )
      ignore(cond.set(false))
      ignore(data.set(None))
    })
  })
  assert_false(zombie_hit.val)
  z_owner.dispose()

  let trigger = g.signal(0)
  let derived = g.signal(0)
  let observed = Ref(-1)
  let log : Array[String] = []
  let (w_owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        let v = trigger.get()
        ignore(derived.set(v * 10))
        log.push("r1:\{v}")
      }),
    )
    ignore(
      g.render_effect(() => {
        let d = derived.get()
        observed.val = d
        log.push("r2:\{d}")
      }),
    )
    ignore(
      g.effect(() => {
        let v = trigger.get()
        log.push("u:\{v}=\{observed.val}")
      }),
    )
  })
  log.clear()
  ignore(trigger.set(3))
  assert_eq(observed.val, 30)
  assert_eq(log[log.length() - 1], "u:3=30")
  w_owner.dispose()

  let g2 = @Reactive.Graph::new()
  let root_sig = g2.signal(1)
  let mut tip = g2.memo(() => root_sig.get() + 1)
  for _ in 1..<2000 {
    let prev = tip
    tip = g2.memo(() => prev.get() + 1)
  }
  assert_eq(tip.get(), 2001)
  ignore(root_sig.set(10))
  assert_eq(tip.get(), 2010)
}

///|
test "disposed owner with_owner + provide guard and owned signal listener release" {
  let g = @Reactive.Graph::new()
  let key : @Reactive.ContextKey[String] = @Reactive.ContextKey::new(
    default="fallback",
  )
  let (owner, _) = g.root(() => {
    assert_true(g.provide(key, "live"))
    assert_eq(g.use_context(key), Some("live"))
  })
  owner.dispose()
  let ok_topo = g
    .topology()
    .with_owner(owner.id(), () => g.provide(key, "leaked"))
  assert_false(ok_topo)
  assert_true(g.topology().context_of(owner.id()) is None)
  let ok_run = g.run_with_owner(owner, () => g.provide(key, "leaked2"))
  assert_false(ok_run)
  assert_eq(g.use_context(key), Some("fallback"))

  // Owned signal clears imperative subscribers on owner disposal and on unsubscribe.
  let seen : Array[Int32] = []
  let (sig_owner, sig) = g.root(() => g.signal(0))
  let cancel1 = sig.subscribe(v => seen.push(v))
  let cancel2 = sig.subscribe(v => seen.push(v * 10))
  ignore(sig.set(2))
  assert_eq(seen, [2, 20])
  cancel1()
  ignore(sig.set(3))
  assert_eq(seen, [2, 20, 30])
  sig_owner.dispose()
  assert_false(sig.try_set(4))
  cancel2()
  assert_eq(seen, [2, 20, 30])
}
