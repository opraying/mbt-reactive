/// - **Overlay**: higher-order — Incremental articulated trees (`IncrTree[T]`), hash-level sequence trees, monoid folds, and demand-driven incremental mergesort.

///|
/// Incremental articulated binary tree with named memoization boundaries.
#derive(Eq, Hash, Debug)
pub(all) enum IncrTree[T] {
  Nil
  Leaf(T)
  Bin(Int32, IncrTree[T], IncrTree[T])
  Named(Name, Int32, IncrTree[T], IncrTree[T])
  Art(Art[IncrTree[T]])
}

///|
pub extend IncrTree with Eq::{equal, not_equal}

///|
pub extend IncrTree with Hash::{hash, hash_combine}

///|
pub extend IncrTree with Debug::{to_repr}

///|
#inline
fn[T] tree_height(t : IncrTree[T]) -> Int32 {
  match t {
    Bin(l, _, _) | Named(_, l, _, _) => l
    Nil | Leaf(_) | Art(_) => 0
  }
}

///|
/// Build a balanced immutable `IncrTree[T]` from an `ArrayView[T]`.
pub fn[T] IncrTree::from_array(values : ArrayView[T]) -> IncrTree[T] {
  fn build(start : Int32, end : Int32) -> IncrTree[T] {
    if start == end {
      Nil
    } else if end - start == 1 {
      Leaf(values[start])
    } else {
      let middle = start + (end - start) / 2
      let left = build(start, middle)
      let right = build(middle, end)
      let level = @ReactiveKernel.tree_level(
        tree_height(left).max(tree_height(right)),
      )
      Bin(level, left, right)
    }
  }
  build(0, values.length())
}

///|
/// Demand all leaves from left to right (or right to left with `reverse=true`).
pub fn[T] IncrTree::to_array(
  self : IncrTree[T],
  reverse~ : Bool = false,
) -> Array[T] {
  let result : Array[T] = []
  let pending : Array[IncrTree[T]] = [self]
  while pending.pop() is Some(tree) {
    match tree {
      Nil => ()
      Leaf(value) => result.push(value)
      Bin(_, left, right) | Named(_, _, left, right) =>
        if reverse {
          pending.push(left)
          pending.push(right)
        } else {
          pending.push(right)
          pending.push(left)
        }
      Art(art) => pending.push(art.force())
    }
  }
  result
}

///|
/// Convert a tree into an `IncrList[T]` preserving in-order `Named` boundaries.
pub fn[T] IncrTree::to_list(self : IncrTree[T]) -> IncrList[T] {
  fn walk(tree : IncrTree[T], tail : IncrList[T]) -> IncrList[T] {
    match tree {
      Nil => tail
      Leaf(x) => Cons(x, tail)
      Bin(_, left, right) => walk(left, walk(right, tail))
      Named(name, _, left, right) => walk(left, Named(name, walk(right, tail)))
      Art(art) => walk(art.force(), tail)
    }
  }
  walk(self, Nil)
}

///|
fn[T : Eq, R : Eq] fold_tree(
  memo : MemoTable[IncrTree[T], R],
  tree : IncrTree[T],
  nil : () -> R,
  leaf : (T) -> R,
  bin : (Int32, R, R) -> R,
  name : (Name, Int32, R, R) -> R,
) -> R {
  match tree {
    Nil => nil()
    Leaf(x) => leaf(x)
    Bin(level, left, right) =>
      bin(
        level,
        fold_tree(memo, left, nil, leaf, bin, name),
        fold_tree(memo, right, nil, leaf, bin, name),
      )
    Named(n, level, left, right) => {
      let (a, b) = name_fork(n)
      let l = memo.named(a, left).force()
      let r = memo.named(b, right).force()
      name(n, level, l, r)
    }
    Art(art) => fold_tree(memo, art.force(), nil, leaf, bin, name)
  }
}

///|
/// Bottom-up fold with separately memoized left/right subtrees at each `Named` boundary.
pub fn[T : Eq, R : Eq] tree_fold_up(
  scope : Scope,
  nil~ : () -> R,
  leaf~ : (T) -> R,
  bin~ : (Int32, R, R) -> R,
  name~ : (Name, Int32, R, R) -> R,
) -> MemoTable[IncrTree[T], R] {
  MemoTable::recursive(scope, (memo, tree) => {
    fold_tree(memo, tree, nil, leaf, bin, name)
  })
}

///|
/// Incrementally aggregate a tree in O(log N) per leaf edit using an associative
/// monoid `(identity, combine)`.
pub fn[T : Eq, R : Eq] monoid_of_tree(
  scope : Scope,
  identity : R,
  leaf : (T) -> R,
  combine : (R, R) -> R,
) -> MemoTable[IncrTree[T], R] {
  tree_fold_up(
    scope,
    nil=() => identity,
    leaf~,
    bin=(_, l, r) => combine(l, r),
    name=(_, _, l, r) => combine(l, r),
  )
}

///|
/// Demand-driven incremental merge sort: caches sorted subtrees at `Named`
/// boundaries and suspends merge tails lazily so demanding a viewport prefix
/// (`to_array(limit=32)`) runs in O(log N + limit) per single-item edit.
pub fn[T : Eq + Compare] mergesort_list_of_tree(
  scope : Scope,
) -> MemoTable[IncrTree[T], IncrList[T]] {
  let merge = merge_table(scope)
  tree_fold_up(
    scope,
    nil=() => Nil,
    leaf=x => Cons(x, Nil),
    bin=(_, l, r) => merge_lists(merge, None, l, None, r),
    name=(name, _, l, r) => {
      let source = name_pair(name_unit(), name)
      let (a, b) = name_fork(source)
      merge_lists(merge, Some(a), l, Some(b), r)
    },
  )
}

///|
fn[T : Hash] sequence_level(value : T) -> Int32 {
  let hasher = Hasher()
  hasher.combine(value)
  hasher.combine(1)
  hasher.finalize().reinterpret_as_uint().ctz() + 1
}

///|
fn[T : Hash + Eq] build_sequence_tree(
  memo : MemoTable[
    (IncrList[T], IncrTree[T], Int32, Int32),
    (IncrTree[T], IncrList[T]),
  ],
  cells : CellTable[IncrTree[T]],
  input : IncrList[T],
  tree : IncrTree[T],
  tree_level : Int32,
  parent_level : Int32,
  reverse : Bool,
) -> (IncrTree[T], IncrList[T]) {
  match input {
    Nil => (tree, Nil)
    Art(art) =>
      build_sequence_tree(
        memo,
        cells,
        art.force(),
        tree,
        tree_level,
        parent_level,
        reverse,
      )
    Cons(head, tail) => {
      let level = sequence_level(head)
      if tree_level <= level && level <= parent_level {
        let (next, rest) = build_sequence_tree(
          memo,
          cells,
          tail,
          Leaf(head),
          0,
          level,
          reverse,
        )
        let combined : IncrTree[T] = if reverse {
          Bin(level, next, tree)
        } else {
          Bin(level, tree, next)
        }
        build_sequence_tree(
          memo, cells, rest, combined, level, parent_level, reverse,
        )
      } else {
        (tree, input)
      }
    }
    Named(name, tail) => {
      let level = 32 + sequence_level(name)
      if tree_level <= level && level <= parent_level {
        let (a, b) = name_fork(name)
        let (next, rest) = memo.named(a, (tail, Nil, 0, level)).force()
        let combined : IncrTree[T] = if reverse {
          Named(name, level, next, tree)
        } else {
          Named(name, level, tree, next)
        }
        let articulated = IncrTree::Art(cells.cell(name, combined))
        memo.named(b, (rest, articulated, level, parent_level)).force()
      } else {
        (tree, input)
      }
    }
  }
}

///|
/// Incrementally convert a named list into a hash-level balanced tree, reusing
/// unaffected named regions across insertions and deletions.
pub fn[T : Hash + Eq] tree_of_list(
  scope : Scope,
  reverse~ : Bool = false,
) -> MemoTable[IncrList[T], IncrTree[T]] {
  let cells = CellTable::new(scope)
  let worker = MemoTable::recursive(scope, (memo, args) => {
    build_sequence_tree(memo, cells, args.0, args.1, args.2, args.3, reverse)
  })
  MemoTable::new(scope, input => {
    let (tree, rest) = build_sequence_tree(
      worker,
      cells,
      input,
      Nil,
      0,
      0x7fffffff,
      reverse,
    )
    guard rest.is_empty() else {
      abort("incomplete sequence tree construction")
    }
    tree
  })
}
