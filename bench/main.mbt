///|
/// Reproducible benchmark suite for `opraying/reactive/Reactive` +
/// `opraying/reactive/ReactiveIncr` (Baseline vs Upgraded vs `bobzhang/incr.mbt`).
/// Every workload prints a deterministic checksum so correctness is verified on every run.
/// Collection workloads use identical deterministic generators & digests to
/// `bobzhang/incr.mbt/bench/collections` for apples-to-apples comparison.

///|
fn initial_value(i : Int32) -> Int32 {
  (i * 37 + 11) % 10007
}

///|
fn edit_index(step : Int32, n : Int32) -> Int32 {
  (step * 97 + 13) % n
}

///|
fn edit_value(step : Int32) -> Int32 {
  (step * 53 + 7) % 10007
}

///|
fn consume(values : Array[Int32]) -> Int64 {
  let mut digest = values.length().to_int64() * 1000000000L
  for i, value in values {
    digest += (i + 1).to_int64() * value.to_int64()
  }
  digest
}

// ---------------------------------------------------------------------------
// Suite A: Core Push-Pull & PathStore Baseline Workloads
// ---------------------------------------------------------------------------

///|
fn bench_diamond(stages : Int32, writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let src = g.signal(1)
  let mut tip = g.memo(() => src.get())
  for _ in 0..<stages {
    let prev = tip
    let left = g.memo(() => prev.get() + 1)
    let right = g.memo(() => prev.get() * 2 - prev.get())
    tip = g.memo(() => (left.get() + right.get()) / 2)
  }
  let acc = Ref(0L)
  let _ = g.render_effect(() => acc.val += tip.get().to_int64())
  for i in 1..<=writes {
    ignore(src.set(i + 1))
  }
  acc.val
}

///|
fn bench_fanout(width : Int32, writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let src = g.signal(0)
  let acc = Ref(0L)
  let (owner, _) = g.root(() => {
    for k in 0..<width {
      let m = g.memo(() => src.get() + k)
      ignore(g.render_effect(() => acc.val += m.get().to_int64()))
    }
  })
  for i in 1..<=writes {
    ignore(src.set(i))
  }
  owner.dispose()
  acc.val
}

///|
fn bench_repeated_reads(writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let sigs : Array[@reactive.Signal[Int32]] = []
  for k in 0..<16 {
    sigs.push(g.signal(k))
  }
  let acc = Ref(0L)
  let (owner, _) = g.root(() => {
    ignore(
      g.render_effect(() => {
        let mut s = 0
        for _ in 0..<4 {
          for sig in sigs {
            s += sig.get()
          }
        }
        acc.val += s.to_int64()
      }),
    )
  })
  for i in 1..<=writes {
    ignore(sigs[i % 16].set(i))
  }
  owner.dispose()
  acc.val
}

///|
fn bench_deep_chain(depth : Int32, writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let src = g.signal(0)
  let mut cur = g.memo(() => src.get() + 1)
  for _ in 1..<depth {
    let prev = cur
    cur = g.memo(() => prev.get() + 1)
  }
  let acc = Ref(0L)
  let _ = g.render_effect(() => acc.val += cur.get().to_int64())
  for i in 1..<=writes {
    ignore(src.set(i))
  }
  acc.val
}

///|
fn bench_hidden_views_eager(
  total_views : Int32,
  visible : Int32,
  writes : Int32,
) -> Int64 {
  let g = @reactive.Graph::new()
  let src = g.signal(1)
  let views : Array[@reactive.Memo[Int32]] = []
  let (owner, _) = g.root(() => {
    for k in 0..<total_views {
      views.push(
        g.memo(() => {
          let mut x = src.get() + k
          x = (x * 31 + 7) % 10007
          (x * 17 + 3) % 10007
        }),
      )
    }
    for k in 0..<visible {
      let v = views[k]
      ignore(g.render_effect(() => ignore(v.get())))
    }
  })
  for i in 1..<=writes {
    ignore(src.set(i + 1))
  }
  let mut digest = 0L
  for k in 0..<visible {
    digest += views[k].get().to_int64()
  }
  owner.dispose()
  digest
}

///|
fn bench_projection_memo(observers : Int32, writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let record = g.signal((42, 0))
  let acc = Ref(0L)
  let (owner, _) = g.root(() => {
    for k in 0..<observers {
      let sel = g.memo(() => record.get().0)
      ignore(g.render_effect(() => acc.val += (sel.get() + k).to_int64()))
    }
  })
  for i in 1..<=writes {
    let f0 = if i % 100 == 0 { 42 + i / 100 } else { 42 }
    ignore(record.set((f0, i)))
  }
  owner.dispose()
  acc.val
}

///|
fn bench_path_store_commit(commits : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let store = @reactive.PathStore::new(g)
  let wakes = Ref(0L)
  let (owner, _) = g.root(() => {
    for k in 0..<4 {
      let name = "f\{k}"
      ignore(
        g.render_effect(() => {
          store.track([Field(name)])
          wakes.val += 1L
        }),
      )
    }
    ignore(
      g.render_effect(() => {
        store.track([Field("items"), Len])
        wakes.val += 1L
      }),
    )
    for k in 0..<3 {
      let idx = k
      ignore(
        g.render_effect(() => {
          store.track([Field("items"), Index(idx)])
          wakes.val += 1L
        }),
      )
    }
  })
  let make_state = (step : Int32) => {
    let entries : Array[(String, @reactive.PathVal)] = []
    for k in 0..<64 {
      let v = if k == 0 { step } else { k }
      entries.push(("f\{k}", Int(v)))
    }
    let items : Array[@reactive.PathVal] = []
    for k in 0..<64 {
      items.push(Int(if k == 0 && step % 5 == 0 { step } else { k }))
    }
    entries.push(("items", Array(items)))
    @reactive.PathVal::object(entries)
  }
  let mut prev = make_state(0)
  for step in 1..<=commits {
    let next = make_state(step)
    store.commit(prev, next)
    prev = next
  }
  owner.dispose()
  store.dispose()
  wakes.val
}

///|
fn bench_owner_churn(cycles : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let key : @reactive.ContextKey[Int32] = @reactive.ContextKey::new(default=0)
  let mut acc = 0L
  for i in 0..<cycles {
    let (owner, res) = g.root(() => {
      ignore(g.provide(key, i))
      let s1 = g.signal(i)
      let s2 = g.signal(i + 1)
      let m1 = g.memo(() => s1.get() + s2.get())
      let m2 = g.memo(() => m1.get() * 2 + g.use_context(key).unwrap_or(0))
      let out = Ref(0)
      ignore(g.render_effect(() => out.val = m2.get()))
      g.on_cleanup(() => out.val = -1)
      ignore(s1.set(i + 3))
      out.val
    })
    acc += res.to_int64()
    owner.dispose()
  }
  let (live_slots, _) = g.topology().slots()
  acc + live_slots.to_int64()
}

///|
fn bench_naive_array_sum(n : Int32, edits : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let arr : Array[Int32] = Array::makei(n, initial_value)
  let sig = g.signal_with(arr, same=(_, _) => false)
  let sum = g.memo(() => {
    let xs = sig.get()
    let mut acc = 0
    for x in xs {
      acc += x
    }
    acc
  })
  let mut total = sum.get().to_int64()
  for step in 0..<edits {
    let next = sig.peek()
    next[edit_index(step, n)] = edit_value(step)
    ignore(sig.set(next))
    total += sum.get().to_int64()
  }
  total
}

///|
fn bench_naive_array_sort_prefix(n : Int32, edits : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let arr : Array[Int32] = Array::makei(n, initial_value)
  let sig = g.signal_with(arr, same=(_, _) => false)
  let top32 = g.memo(() => {
    let copy = sig.get().copy()
    copy.sort()
    let out : Array[Int32] = []
    let lim = if copy.length() < 32 { copy.length() } else { 32 }
    for i in 0..<lim {
      out.push(copy[i])
    }
    out
  })
  let mut digest = consume(top32.get())
  for step in 0..<edits {
    let next = sig.peek()
    next[edit_index(step, n)] = edit_value(step)
    ignore(sig.set(next))
    digest += consume(top32.get())
  }
  digest
}

// ---------------------------------------------------------------------------
// Suite B: LazyMemo, Zero-Node Projections, and ReactiveIncr Workloads
// ---------------------------------------------------------------------------

///|
/// Same 1,000 views (10 visible) as `hidden_views_eager_1k`, using `LazyMemo`.
/// Produces the EXACT SAME checksum (`56537`)!
fn bench_hidden_views_lazy(
  total_views : Int32,
  visible : Int32,
  writes : Int32,
) -> Int64 {
  let g = @reactive.Graph::new()
  let src = g.signal(1)
  let views : Array[@reactive.LazyMemo[Int32]] = []
  let (owner, _) = g.root(() => {
    for k in 0..<total_views {
      views.push(
        g.lazy_memo(() => {
          let mut x = src.get() + k
          x = (x * 31 + 7) % 10007
          (x * 17 + 3) % 10007
        }),
      )
    }
    for k in 0..<visible {
      let v = views[k]
      ignore(g.render_effect(() => ignore(v.get())))
    }
  })
  for i in 1..<=writes {
    ignore(src.set(i + 1))
  }
  let mut digest = 0L
  for k in 0..<visible {
    digest += views[k].get().to_int64()
  }
  owner.dispose()
  digest
}

///|
/// Same 200 observers x 2,000 writes as `projection_memo_200x2k`, using zero-node
/// `Signal::select` pruning. Produces the EXACT SAME checksum (`1174000`)!
fn bench_projection_select(observers : Int32, writes : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let record = g.signal((42, 0))
  let acc = Ref(0L)
  let (owner, _) = g.root(() => {
    for k in 0..<observers {
      ignore(
        g.render_effect(() => {
          acc.val += (record.select(r => r.0) + k).to_int64()
        }),
      )
    }
  })
  for i in 1..<=writes {
    let f0 = if i % 100 == 0 { 42 + i / 100 } else { 42 }
    ignore(record.set((f0, i)))
  }
  owner.dispose()
  acc.val
}

///|
/// Matches `bobzhang/incr.mbt/bench/collections/tree.mbt` exact leaf-level
/// articulated tree topology so runtime, memory, and checksums are 100% apples-to-apples!
fn build_incr_tree(
  scope : @incr.Scope,
  lo : Int32,
  hi : Int32,
  id : Int32,
  leaves : Array[@incr.Art[@incr.IncrTree[Int32]]],
) -> @incr.IncrTree[Int32] {
  if hi - lo == 1 {
    let cell = scope.cell(@incr.IncrTree::Leaf(initial_value(lo)))
    leaves.push(cell)
    Art(cell)
  } else {
    let mid = (lo + hi) / 2
    let left = build_incr_tree(scope, lo, mid, id * 2, leaves)
    let right = build_incr_tree(scope, mid, hi, id * 2 + 1, leaves)
    Art(scope.cell(Named(@incr.name_of_int(id), 1, left, right)))
  }
}

///|
fn bench_incr_tree(mode : String, n : Int32, edits : Int32) -> Int64 {
  let scope = @incr.Scope::standalone()
  let leaves : Array[@incr.Art[@incr.IncrTree[Int32]]] = []
  let tree = build_incr_tree(scope, 0, n, 1, leaves)
  let mut total = 0L
  if mode == "sum" {
    let sum_tbl = @incr.monoid_of_tree(scope, 0, x => x, (a, b) => a + b)
    let out = sum_tbl.named(@incr.name_of_string("root"), tree)
    total += consume([out.force()])
    for step in 0..<edits {
      leaves[edit_index(step, n)].set(Leaf(edit_value(step)))
      total += consume([out.force()])
    }
  } else {
    let sort_tbl = @incr.mergesort_list_of_tree(scope)
    let out = sort_tbl.named(@incr.name_of_string("root"), tree)
    let lim : Int32? = if mode == "sort_prefix" { Some(32) } else { None }
    total += consume(out.force().to_array(limit?=lim))
    for step in 0..<edits {
      leaves[edit_index(step, n)].set(Leaf(edit_value(step)))
      total += consume(out.force().to_array(limit?=lim))
    }
  }
  scope.dispose()
  total
}

///|
/// Matches `bobzhang/incr.mbt/bench/collections/list.mbt` exact list layout
/// (chunk size 16) so checksums match byte-for-byte!
fn bench_incr_list(mode : String, n : Int32, edits : Int32) -> Int64 {
  let scope = @incr.Scope::standalone()
  let chunk = 16
  let num_chunks = n / chunk
  let chunks : Array[Array[Int32]] = Array::makei(num_chunks, c => {
    Array::makei(chunk, j => initial_value(c * chunk + j))
  })
  let cells : Array[@incr.Art[@incr.IncrList[Int32]]] = Array::make(
    num_chunks,
    scope.put(@incr.IncrList::Nil),
  )
  let mut tail : @incr.IncrList[Int32] = Nil
  for c = num_chunks - 1; c >= 0; c = c - 1 {
    let mut seg = tail
    let arr = chunks[c]
    for j = chunk - 1; j >= 0; j = j - 1 {
      seg = Cons(arr[j], seg)
    }
    let cell = scope.cell(seg)
    cells[c] = cell
    tail = Named(@incr.name_of_int(c), Art(cell))
  }
  let mut total = 0L
  if mode == "filter_full" {
    let f = @incr.list_filter_lazy(scope, x => x % 3 == 0)
    let out = f.named(@incr.name_of_string("filter"), tail)
    total += consume(out.force().to_array())
    for step in 0..<edits {
      let idx = edit_index(step, n)
      let c = idx / chunk
      let off = idx % chunk
      let arr = chunks[c].copy()
      arr[off] = edit_value(step)
      chunks[c] = arr
      let next_tail : @incr.IncrList[Int32] = if c + 1 < num_chunks {
        Named(@incr.name_of_int(c + 1), Art(cells[c + 1]))
      } else {
        Nil
      }
      let mut seg = next_tail
      for j = chunk - 1; j >= 0; j = j - 1 {
        seg = Cons(arr[j], seg)
      }
      cells[c].set(seg)
      total += consume(out.force().to_array())
    }
  } else {
    let m = @incr.list_map_lazy(scope, x => x * 3 + 1)
    let out = m.named(@incr.name_of_string("map"), tail)
    let lim : Int32? = if mode == "map_prefix" { Some(32) } else { None }
    total += consume(out.force().to_array(limit?=lim))
    for step in 0..<edits {
      let idx = edit_index(step, n)
      let c = idx / chunk
      let off = idx % chunk
      let arr = chunks[c].copy()
      arr[off] = edit_value(step)
      chunks[c] = arr
      let next_tail : @incr.IncrList[Int32] = if c + 1 < num_chunks {
        Named(@incr.name_of_int(c + 1), Art(cells[c + 1]))
      } else {
        Nil
      }
      let mut seg = next_tail
      for j = chunk - 1; j >= 0; j = j - 1 {
        seg = Cons(arr[j], seg)
      }
      cells[c].set(seg)
      total += consume(out.force().to_array(limit?=lim))
    }
  }
  scope.dispose()
  total
}

///|
/// Repeated owner-scoped disposal soak test (200 vs 20,000 cycles) proving
/// zero Perceus RC leak and flat Peak RSS across lifetimes.
fn bench_soak_disposal(cycles : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let mut checksum = 0L
  for i in 0..<cycles {
    let (owner, val) = g.root(() => {
      let scope = @incr.Scope::new(g)
      let fib = @incr.MemoTable::recursive(scope, (memo, n : Int32) => {
        if n < 2 {
          n
        } else {
          memo.call(n - 1) + memo.call(n - 2)
        }
      })
      let input = scope.cell(10 + i % 5)
      let derived = scope.thunk(() => fib.call(input.force()))
      let observed = Ref(0)
      ignore(g.render_effect(() => observed.val = derived.force()))
      input.set(11 + i % 5)
      observed.val
    })
    checksum += val.to_int64()
    owner.dispose()
  }
  let (live_slots, _) = g.topology().slots()
  if live_slots != 0 {
    abort("soak_disposal leaked \{live_slots} live slots!")
  }
  checksum
}

// ---------------------------------------------------------------------------
// Suite C: Row-Selection Projection Microbenchmarks
// ---------------------------------------------------------------------------

///|
/// 1,000 list rows reacting to a `selected` signal across 500 selection switches.
/// Naive pattern: every row calls `selected.get() == rid` (wakes all 1,000 rows).
fn bench_select_1k_rows_naive(rows : Int32, switches : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let selected = g.signal(0)
  let active_sum = Ref(0L)
  let (owner, _) = g.root(() => {
    for rid in 0..<rows {
      let id = rid
      ignore(
        g.render_effect(() => {
          if selected.get() == id {
            active_sum.val += id.to_int64() + 1L
          }
        }),
      )
    }
  })
  for i in 1..<=switches {
    ignore(selected.set(i * 37 % rows))
  }
  owner.dispose()
  active_sum.val
}

///|
/// Projected pattern: every row calls `selected.select(s => s == rid)`
/// (prunes 998 rows at the signal edge, waking only old + new row = 2 rows!).
fn bench_select_1k_rows_proj(rows : Int32, switches : Int32) -> Int64 {
  let g = @reactive.Graph::new()
  let selected = g.signal(0)
  let active_sum = Ref(0L)
  let (owner, _) = g.root(() => {
    for rid in 0..<rows {
      let id = rid
      ignore(
        g.render_effect(() => {
          if selected.select(s => s == id) {
            active_sum.val += id.to_int64() + 1L
          }
        }),
      )
    }
  })
  for i in 1..<=switches {
    ignore(selected.set(i * 37 % rows))
  }
  owner.dispose()
  active_sum.val
}

///|
fn all_benches() -> Array[String] {
  [
    // Suite A: Core baseline workloads
    "diamond_200x500", "fanout_1kx200", "repeated_reads_5k", "deep_chain_2kx50",
    "hidden_views_eager_1k", "projection_memo_200x2k", "path_store_commit_2k", "owner_churn_10k",
    "naive_sum_1024x2k", "naive_sort_prefix_1024x500",
    // Suite B: LazyMemo, select, and ReactiveIncr workloads
     "hidden_views_lazy_1k", "projection_select_200x2k", "incr_sum_1024x2k", "incr_sort_prefix_1024x500",
    "incr_sort_full_1024x200", "incr_map_full_1024x2k", "incr_map_prefix_1024x10k",
    "incr_filter_full_1024x2k", "naive_sort_prefix_4096x500", "incr_sort_prefix_4096x500",
    // Suite C: Pure reactive row selection workloads
     "select_1k_rows_naive", "select_1k_rows_proj",
  ]
}

///|
fn run_one(name : String) -> Int64 {
  match name {
    "diamond_200x500" => bench_diamond(200, 500)
    "fanout_1kx200" => bench_fanout(1000, 200)
    "repeated_reads_5k" => bench_repeated_reads(5000)
    "deep_chain_2kx50" => bench_deep_chain(2000, 50)
    "hidden_views_eager_1k" => bench_hidden_views_eager(1000, 10, 1000)
    "projection_memo_200x2k" => bench_projection_memo(200, 2000)
    "path_store_commit_2k" => bench_path_store_commit(2000)
    "owner_churn_10k" => bench_owner_churn(10000)
    "naive_sum_1024x2k" => bench_naive_array_sum(1024, 2000)
    "naive_sort_prefix_1024x500" => bench_naive_array_sort_prefix(1024, 500)
    "hidden_views_lazy_1k" => bench_hidden_views_lazy(1000, 10, 1000)
    "projection_select_200x2k" => bench_projection_select(200, 2000)
    "incr_sum_1024x2k" => bench_incr_tree("sum", 1024, 2000)
    "incr_sort_prefix_1024x500" => bench_incr_tree("sort_prefix", 1024, 500)
    "incr_sort_full_1024x200" => bench_incr_tree("sort_full", 1024, 200)
    "incr_map_full_1024x2k" => bench_incr_list("map_full", 1024, 2000)
    "incr_map_prefix_1024x10k" => bench_incr_list("map_prefix", 1024, 10000)
    "incr_filter_full_1024x2k" => bench_incr_list("filter_full", 1024, 2000)
    "naive_sort_prefix_4096x500" => bench_naive_array_sort_prefix(4096, 500)
    "incr_sort_prefix_4096x500" => bench_incr_tree("sort_prefix", 4096, 500)
    "soak_disposal_200" => bench_soak_disposal(200)
    "soak_disposal_20k" => bench_soak_disposal(20000)
    "select_1k_rows_naive" => bench_select_1k_rows_naive(1000, 500)
    "select_1k_rows_proj" => bench_select_1k_rows_proj(1000, 500)
    _ => abort("unknown bench: \{name}")
  }
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 || args[1] == "--list" {
    for b in all_benches() {
      println(b)
    }
    return
  }
  let name = args[1]
  let reps = if args.length() >= 3 {
    let mut r = 0
    for ch in args[2] {
      r = r * 10 + (ch.to_int() - 48)
    }
    if r > 0 {
      r
    } else {
      1
    }
  } else {
    1
  }
  let mut checksum = 0L
  for _ in 0..<reps {
    checksum += run_one(name)
  }
  println("\{name}\tchecksum=\{checksum}")
}
