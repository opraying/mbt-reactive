/// - **Overlay**: c-procedural — Formally verified epoch/version monotonicity, saturating counters, arena generation bumps, and batch-depth counters wired into `ReactiveTopology`, `Reactive`, and `ReactiveIncr`.

///|
/// Maximum `Int64` counter value; saturating increments stop here (`Int64` max).
pub const COUNTER_MAX : Int64 = 9223372036854775807L

///|
/// Maximum generation/depth value before wrap guards engage (`Int32` max-ish bound).
pub const GEN_MAX : Int32 = 2147483647

///|
/// Saturating increment of a non-negative `Int64` telemetry counter:
/// increases by `1` below `COUNTER_MAX` and is absorbed at `COUNTER_MAX`.
#inline
pub fn counter_sat_inc(
  value : Int64,
) -> Int64 where {
  proof_require: 0L <= value,
  proof_require: value <= COUNTER_MAX,
  proof_ensure: r => value <= r,
  proof_ensure: r => value == COUNTER_MAX || r == value + 1L,
  proof_ensure: r => value != COUNTER_MAX || r == COUNTER_MAX,
} {
  if value == COUNTER_MAX {
    value
  } else {
    value + 1L
  }
}

///|
/// Advance a topology epoch (`exec`) by one: strictly monotone, never wraps
/// for inputs below `COUNTER_MAX`.
#inline
pub fn epoch_next(
  epoch : Int64,
) -> Int64 where {
  proof_require: 0L <= epoch,
  proof_require: epoch < COUNTER_MAX,
  proof_ensure: r => r == epoch + 1L,
  proof_ensure: r => epoch < r,
} {
  epoch + 1L
}

///|
/// Whether a memo that last stamped `updated_at` may be re-stamped at `time`
/// (the `updated_at <= time` guard suppressing stale notifications).
#inline
pub fn can_stamp_epoch(
  updated_at : Int64,
  time : Int64,
) -> Bool where {
  proof_ensure: r => r == (updated_at <= time),
} {
  updated_at <= time
}

///|
/// Next arena generation for a reused slot: `gen + 1`, wrapping to `1` at or
/// beyond `GEN_MAX` or below `1` so a recycled slot never reuses generation `0`.
#inline
pub fn generation_next(
  gen : Int32,
) -> Int32 where {
  proof_require: 1 <= gen,
  proof_require: gen < GEN_MAX,
  proof_ensure: r => r == gen + 1,
  proof_ensure: r => gen < r,
} {
  if gen >= GEN_MAX {
    1
  } else if gen < 1 {
    1
  } else {
    gen + 1
  }
}

///|
/// Bump a monotonic `Int32` version (for example `PathNode::version`) by one.
#inline
pub fn version_bump(
  version : Int32,
) -> Int32 where {
  proof_require: 0 <= version,
  proof_require: version < GEN_MAX,
  proof_ensure: r => r == version + 1,
  proof_ensure: r => version < r,
} {
  version + 1
}

///|
/// Maximum supported nested batch/untracked depth (`1000000`).
pub const DEPTH_MAX : Int32 = 1000000

///|
/// Enter one nesting level of a batch/untracked counter (`depth + 1`).
#inline
pub fn depth_inc(
  depth : Int32,
) -> Int32 where {
  proof_require: 0 <= depth,
  proof_require: depth < DEPTH_MAX,
  proof_ensure: r => r == depth + 1,
  proof_ensure: r => depth < r,
  proof_ensure: r => 0 <= r,
} {
  depth + 1
}

///|
/// Leave one nesting level of a batch/untracked counter, saturating at `0`
/// so the counter can never underflow below zero.
#inline
pub fn depth_dec_saturating(
  depth : Int32,
) -> Int32 where {
  proof_require: 0 <= depth,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => depth != 0 || r == 0,
  proof_ensure: r => depth == 0 || r == depth - 1,
} {
  if depth > 0 {
    depth - 1
  } else {
    0
  }
}

///|
/// Whether a batch must flush now: exactly when the nesting depth is `0`.
#inline
pub fn should_flush_at_zero(
  depth : Int32,
) -> Bool where {
  proof_require: 0 <= depth,
  proof_ensure: r => r == (depth == 0),
} {
  depth == 0
}
