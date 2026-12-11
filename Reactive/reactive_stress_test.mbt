///|
test "stress: 5000-node fanout + 10000 signal updates (batch and unbatched)" {
  let g = @Reactive.Graph::new()
  let src = g.signal(0)
  let mut acc = 0L
  let (owner, _) = g.root(fn() {
    for i = 0; i < 2500; i = i + 1 {
      let m = g.memo(fn() { src.get() + i })
      ignore(g.render_effect(fn() { acc += m.get().to_int64() }))
    }
  })
  // 5,000 reactive nodes (2,500 memos + 2,500 effects)
  assert_true(acc > 0L)

  // 10,000 batched signal updates -> single flush
  acc = 0L
  g.batch(fn() {
    for s = 1; s <= 10000; s = s + 1 {
      ignore(src.set(s))
    }
  })
  let expected_final = 2500L * 10000L + 2500L * 2499L / 2L
  assert_eq(acc, expected_final)

  // 10,000 unbatched signal updates on a single-memo + effect chain
  let s2 = g.signal(0)
  let mut acc2 = 0L
  let (owner2, _) = g.root(fn() {
    let m2 = g.memo(fn() { s2.get() * 2 })
    ignore(g.render_effect(fn() { acc2 += m2.get().to_int64() }))
  })
  acc2 = 0L
  for s = 1; s <= 10000; s = s + 1 {
    ignore(s2.set(s))
  }
  assert_eq(acc2, 10000L * 10001L)

  owner.dispose()
  owner2.dispose()
}
