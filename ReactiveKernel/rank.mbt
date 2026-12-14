/// - **Overlay**: c-procedural — Formally verified topological rank/height monotonicity and overflow-safe binary-search midpoints wired into `Reactive`, `ReactiveIncr`, and keyed reconciliation.

///|
/// Maximum supported topological rank / tree height (`1000000`).
pub const RANK_MAX : Int32 = 1000000

///|
/// Rank of a child node directly below `parent_rank`: `parent_rank + 1`.
#inline
pub fn child_rank(
  parent_rank : Int32,
) -> Int32 where {
  proof_require: 0 <= parent_rank,
  proof_require: parent_rank < RANK_MAX,
  proof_ensure: r => r == parent_rank + 1,
  proof_ensure: r => parent_rank < r,
  proof_ensure: r => r <= RANK_MAX,
} {
  parent_rank + 1
}

///|
/// Height/level of a binary tree whose taller child has level `child_max`:
/// `child_max + 1`, strictly above both children.
#inline
pub fn tree_level(
  child_max : Int32,
) -> Int32 where {
  proof_require: 0 <= child_max,
  proof_require: child_max < RANK_MAX,
  proof_ensure: r => r == child_max + 1,
  proof_ensure: r => child_max < r,
} {
  child_max + 1
}

///|
/// Whether a DAG edge `parent -> child` respects topological rank order
/// (`parent_rank < child_rank`) within rank bounds.
#inline
pub fn rank_edge_ok(
  parent_rank : Int32,
  child_rank_value : Int32,
) -> Bool where {
  proof_require: 0 <= parent_rank,
  proof_require: parent_rank <= RANK_MAX,
  proof_require: 0 <= child_rank_value,
  proof_require: child_rank_value <= RANK_MAX,
  proof_ensure: r => !r || parent_rank < child_rank_value,
  proof_ensure: r => parent_rank < child_rank_value || r == false,
} {
  parent_rank < child_rank_value
}

///|
/// Verify rank edges compose along a chain: if a child edge is rank-valid
/// and a grandchild edge is rank-valid, the transitive edge is rank-valid.
#inline
pub fn rank_edge_transitive_check(
  a : Int32,
  b : Int32,
  c : Int32,
) -> Bool where {
  proof_require: a < b,
  proof_require: b < c,
  proof_require: a <= RANK_MAX,
  proof_require: 0 <= a,
  proof_require: c <= RANK_MAX,
  proof_require: 0 <= c,
  proof_ensure: r => r == true,
} {
  a < c
}

///|
/// Overflow-safe binary-search midpoint `lo + (hi - lo) / 2` inside `[lo, hi]`:
/// at least `lo`, below `hi` for non-empty ranges, and equal to `lo` when empty.
#inline
pub fn midpoint(
  lo : Int32,
  hi : Int32,
) -> Int32 where {
  proof_require: 0 <= lo,
  proof_require: lo <= hi,
  proof_require: hi <= RANK_MAX,
  proof_ensure: r => lo <= r,
  proof_ensure: r => r <= hi,
  proof_ensure: r => lo == hi || r < hi,
  proof_ensure: r => lo != hi || r == lo,
} {
  lo + (hi - lo) / 2
}

///|
/// Verify `child_rank` agrees with the specification-level rank step.
#inline
pub fn child_rank_matches_logic(
  parent_rank : Int32,
  child : Int32,
) -> Bool where {
  proof_require: 0 <= parent_rank,
  proof_require: parent_rank < RANK_MAX,
  proof_require: rank_step_logic(parent_rank) == child,
  proof_ensure: r => r == true,
} {
  child_rank(parent_rank) == child
}
