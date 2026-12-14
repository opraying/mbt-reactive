/// - **Overlay**: higher-order — Incremental articulated lists (`IncrList[T]`), lazy map/filter/merge, and viewport prefix demand.

///|
/// Incremental articulated list with lazy named memoization boundaries.
#derive(Eq, Hash, Debug)
pub(all) enum IncrList[T] {
  Nil
  Cons(T, IncrList[T])
  Named(Name, IncrList[T])
  Art(Art[IncrList[T]])
}

///|
pub extend IncrList with Eq::{equal, not_equal}

///|
pub extend IncrList with Hash::{hash, hash_combine}

///|
pub extend IncrList with Debug::{to_repr}

///|
/// Build an `IncrList[T]` from an `ArrayView[T]`.
pub fn[T] IncrList::from_array(values : ArrayView[T]) -> IncrList[T] {
  let mut result : IncrList[T] = Nil
  for value in values.rev_iter() {
    result = Cons(value, result)
  }
  result
}

///|
/// Demand at most `limit` elements (e.g. a virtualized viewport window), or the
/// entire list when omitted. Unviewed named tails remain completely lazy.
pub fn[T] IncrList::to_array(self : IncrList[T], limit? : Int32) -> Array[T] {
  let result : Array[T] = match limit {
    Some(k) => Array(capacity=k.max(0).min(1024))
    None => []
  }
  let has_limit = limit is Some(_)
  let max_len = match limit {
    Some(k) => k
    None => 0
  }
  let mut rest = self
  while !has_limit || result.length() < max_len {
    match rest {
      Nil => break
      Cons(value, tail) => {
        result.push(value)
        rest = tail
      }
      Named(_, tail) => rest = tail
      Art(art) => rest = art.force()
    }
  }
  result
}

///|
/// Demand and split the head element and remaining tail of this list, or `None` if empty.
pub fn[T] IncrList::uncons(self : IncrList[T]) -> (T, IncrList[T])? {
  for rest = self {
    match rest {
      Nil => break None
      Cons(value, tail) => break Some((value, tail))
      Named(_, tail) => continue tail
      Art(art) => continue art.force()
    }
  }
}

///|
/// Return whether this articulated list contains no elements.
pub fn[T] IncrList::is_empty(self : IncrList[T]) -> Bool {
  self.uncons() is None
}

///|
/// Force all articulated tails eagerly and return a plain `IncrList[T]`.
pub fn[T] IncrList::eager(self : IncrList[T]) -> IncrList[T] {
  match self {
    Nil => Nil
    Cons(head, tail) => Cons(head, tail.eager())
    Named(name, tail) => Named(name, tail.eager())
    Art(art) => art.force().eager()
  }
}

///|
fn[A : Eq, B : Eq] map_list(
  memo : MemoTable[IncrList[A], IncrList[B]],
  input : IncrList[A],
  body : (A) -> B,
) -> IncrList[B] {
  match input {
    Nil => Nil
    Cons(head, tail) => Cons(body(head), map_list(memo, tail, body))
    Named(name, tail) => Named(name, Art(memo.named(name, tail)))
    Art(art) => map_list(memo, art.force(), body)
  }
}

///|
/// Create a reusable lazy list mapper that suspends at `Named` boundaries.
pub fn[A : Eq, B : Eq] list_map_lazy(
  scope : Scope,
  body : (A) -> B,
) -> MemoTable[IncrList[A], IncrList[B]] {
  MemoTable::recursive(scope, (memo, input) => map_list(memo, input, body))
}

///|
fn[T : Eq] filter_list(
  memo : MemoTable[IncrList[T], IncrList[T]],
  input : IncrList[T],
  predicate : (T) -> Bool,
) -> IncrList[T] {
  match input {
    Nil => Nil
    Cons(head, tail) =>
      if predicate(head) {
        Cons(head, filter_list(memo, tail, predicate))
      } else {
        filter_list(memo, tail, predicate)
      }
    Named(name, tail) => Named(name, Art(memo.named(name, tail)))
    Art(art) => filter_list(memo, art.force(), predicate)
  }
}

///|
/// Create a reusable lazy list filter that suspends at `Named` boundaries.
pub fn[T : Eq] list_filter_lazy(
  scope : Scope,
  predicate : (T) -> Bool,
) -> MemoTable[IncrList[T], IncrList[T]] {
  MemoTable::recursive(scope, (memo, input) => {
    filter_list(memo, input, predicate)
  })
}

///|
fn[T] with_name(name : Name?, list : IncrList[T]) -> IncrList[T] {
  match name {
    None => list
    Some(name) => Named(name, list)
  }
}

///|
fn[T : Eq + Compare] merge_lists(
  memo : MemoTable[(Name?, IncrList[T], Name?, IncrList[T]), IncrList[T]],
  left_name : Name?,
  left : IncrList[T],
  right_name : Name?,
  right : IncrList[T],
) -> IncrList[T] {
  match left {
    Nil => with_name(right_name, right)
    Named(name, tail) => merge_lists(memo, Some(name), tail, right_name, right)
    Art(art) => merge_lists(memo, left_name, art.force(), right_name, right)
    Cons(a, atail) =>
      match right {
        Nil => with_name(left_name, left)
        Named(name, tail) =>
          merge_lists(memo, left_name, left, Some(name), tail)
        Art(art) => merge_lists(memo, left_name, left, right_name, art.force())
        Cons(b, btail) =>
          if a <= b {
            match left_name {
              None => Cons(a, merge_lists(memo, None, atail, right_name, right))
              Some(name) => {
                let (call_name, output_name) = name_fork(name)
                let tail = memo.named(
                  call_name,
                  (None, atail, right_name, right),
                )
                Named(output_name, Cons(a, Art(tail)))
              }
            }
          } else {
            match right_name {
              None => Cons(b, merge_lists(memo, left_name, left, None, btail))
              Some(name) => {
                let (call_name, output_name) = name_fork(name)
                let tail = memo.named(call_name, (left_name, left, None, btail))
                Named(output_name, Cons(b, Art(tail)))
              }
            }
          }
      }
  }
}

///|
fn[T : Eq + Compare] merge_table(
  scope : Scope,
) -> MemoTable[(Name?, IncrList[T], Name?, IncrList[T]), IncrList[T]] {
  MemoTable::recursive(scope, (memo, args) => {
    merge_lists(memo, args.0, args.1, args.2, args.3)
  })
}

///|
/// Create a reusable lazy stable merge table for two sorted articulated lists.
pub fn[T : Eq + Compare] list_merge(
  scope : Scope,
) -> MemoTable[(IncrList[T], IncrList[T]), IncrList[T]] {
  let memo = merge_table(scope)
  MemoTable::new(scope, args => merge_lists(memo, None, args.0, None, args.1))
}
