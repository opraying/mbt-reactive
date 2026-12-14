/// - **Overlay**: c-procedural — Formally verified reactive dirty-state lattice (`Clean < Check < Dirty`), notify/downstream dirtying decisions, and memo cache-hit predicate wired into `ReactiveTopology/schedule.mbt`.

///|
/// Topology state code for a clean (up-to-date) computation (`0`).
pub const STATE_CLEAN : Int32 = 0

///|
/// Topology state code for a definitely-dirty computation (`Dirty`, `1`).
pub const STATE_STALE : Int32 = 1

///|
/// Topology state code for a maybe-dirty computation (`Check`/`Pending`, `2`).
pub const STATE_PENDING : Int32 = 2

///|
/// Decision returned by `notify_decision`: the observer's next state and
/// whether it must be (re-)queued for update/effect execution and whether
/// dirtying must propagate further downstream.
#valtype
pub(all) struct NotifyDecision {
  next_state : Int32
  queue_update : Bool
  queue_effect : Bool
  propagate : Bool
}

///|
/// Rank of a topology state in the `Clean < Check < Dirty` lattice:
/// `Clean -> 0`, `Pending` (`Check`) `-> 1`, `Stale` (`Dirty`) `-> 2`.
#inline
pub fn state_rank(
  state : Int32,
) -> Int32 where {
  proof_require: 0 <= state,
  proof_require: state <= 2,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r <= 2,
  proof_ensure: r => state != STATE_CLEAN || r == 0,
  proof_ensure: r => state != STATE_PENDING || r == 1,
  proof_ensure: r => state != STATE_STALE || r == 2,
} {
  if state == STATE_PENDING {
    1
  } else if state == STATE_STALE {
    2
  } else {
    0
  }
}

///|
/// Verify the lattice order `Clean < Check < Dirty` and rank monotonicity
/// of dirtying transitions (`Clean -> Check -> Dirty` never decreases rank).
#inline
pub fn lattice_order_check(
  clean_state : Int32,
  pending_state : Int32,
  stale_state : Int32,
) -> Bool where {
  proof_require: clean_state == STATE_CLEAN,
  proof_require: pending_state == STATE_PENDING,
  proof_require: stale_state == STATE_STALE,
  proof_ensure: r => r == true,
} {
  let rc = state_rank(clean_state)
  let rp = state_rank(pending_state)
  let rd = state_rank(stale_state)
  rc < rp && rp < rd && rc == 0 && rp == 1 && rd == 2
}

///|
/// Decide how `Topology::notify` must dirty one observer.
///
/// A disposed observer absorbs the notification (state unchanged, never
/// queued). Any live observer becomes `Dirty` (`STATE_STALE`) and is queued
/// (memos via the update queue unless lazy; other computations via the
/// effect queue) — including `Stale`/`Pending` observers, so an observer
/// stranded `Stale` by a runaway queue clear is re-queued on the next
/// notification instead of being skipped forever, while an observer already
/// queued in the current round (`queued_this_round`) is not enqueued again.
/// `propagate` (further
/// downstream dirtying) is set exactly for a fresh `Clean -> Dirty`
/// transition, preserving single-visit downstream marking.
#inline
pub fn notify_decision(
  state : Int32,
  is_memo : Bool,
  is_lazy : Bool,
  disposed : Bool,
  queued_this_round : Bool,
) -> NotifyDecision where {
  proof_require: 0 <= state,
  proof_require: state <= 2,
  proof_ensure: r => !(r.queue_update && r.queue_effect),
  proof_ensure: r => disposed || r.next_state == STATE_STALE,
  proof_ensure: r => !disposed || r.next_state == state,
  proof_ensure: r => r.propagate == (!disposed && state == STATE_CLEAN),
  proof_ensure: r => {
    disposed || !is_memo || is_lazy || queued_this_round || r.queue_update
  },
  proof_ensure: r => disposed || is_memo || queued_this_round || r.queue_effect,
  proof_ensure: r => {
    !r.queue_update || (is_memo && !is_lazy && !disposed && !queued_this_round)
  },
  proof_ensure: r => {
    !r.queue_effect || (!is_memo && !disposed && !queued_this_round)
  },
} {
  if disposed {
    {
      next_state: state,
      queue_update: false,
      queue_effect: false,
      propagate: false,
    }
  } else if is_memo {
    {
      next_state: STATE_STALE,
      queue_update: !is_lazy && !queued_this_round,
      queue_effect: false,
      propagate: state == STATE_CLEAN,
    }
  } else {
    {
      next_state: STATE_STALE,
      queue_update: false,
      queue_effect: !queued_this_round,
      propagate: state == STATE_CLEAN,
    }
  }
}

///|
/// Decide whether downstream marking (`Topology::mark_downstream`) must move
/// an observer from `Clean` to `Check` (`STATE_PENDING`): only a live `Clean`
/// observer that is not skipped as currently-running-ahead may be marked.
#inline
pub fn downstream_should_mark_pending(
  state : Int32,
  disposed : Bool,
  skip_running_ahead : Bool,
) -> Bool where {
  proof_require: 0 <= state,
  proof_require: state <= 2,
  proof_ensure: r => {
    !r || (state == STATE_CLEAN && !disposed && !skip_running_ahead)
  },
  proof_ensure: r => {
    !(state == STATE_CLEAN && !disposed && !skip_running_ahead) || r
  },
} {
  state == STATE_CLEAN && !disposed && !skip_running_ahead
}

///|
/// Whether a memo node may serve its cached value without recomputation:
/// exactly when it is `Clean` and its last evaluation did not fail.
#inline
pub fn memo_cache_hit(
  state : Int32,
  failed : Bool,
) -> Bool where {
  proof_require: 0 <= state,
  proof_require: state <= 2,
  proof_ensure: r => !r || (state == STATE_CLEAN && !failed),
  proof_ensure: r => !(state == STATE_CLEAN && !failed) || r,
} {
  state == STATE_CLEAN && !failed
}
