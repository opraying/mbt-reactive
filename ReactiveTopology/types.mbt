/// - **Overlay**: higher-order — Value-free reactive topology constants, node kinds, context frames, and arena structures.

///|
/// Sentinel indicating no node (no active listener or owner).
pub const NONE : Int32 = -1

///|
/// Sentinel indicating an unowned root that is never automatically disposed.
pub const UNOWNED : Int32 = -2

///|
/// Sentinel indicating the enclosing owner was disposed while running:
/// any node allocated under it is disposed immediately.
pub const DISPOSED : Int32 = -3

///|
fn is_node(owner : Int32) -> Bool {
  owner >= 0
}

///|
const CLEAN : Int32 = 0

///|
const STALE : Int32 = 1

///|
const PENDING : Int32 = 2

///|
/// Maximum computation runs in a single flush round before tripping the runaway guard.
pub const MAX_RUNS : Int64 = 1000000L

///|
/// Discriminator for each slot in a `Topology` arena.
#derive(Eq, Debug)
pub(all) enum Kind {
  /// A writable reactive source cell.
  Signal
  /// A cached derived computation (eager or demand-driven lazy).
  Memo
  /// A render effect (runs first in each update round, before user effects).
  Effect
  /// A user effect (runs after all memo and render-effect waves settle).
  UserEffect
  /// An ownership scope that runs no computation of its own.
  Root
  /// A released slot sitting in the arena free list.
  Free
}

///|
pub extend Kind with Eq::{equal, not_equal}

///|
pub extend Kind with Debug::{to_repr}

///|
pub impl Show for Kind with fn output(self, logger) {
  let label = match self {
    Signal => "Signal"
    Memo => "Memo"
    Effect => "Effect"
    UserEffect => "UserEffect"
    Root => "Root"
    Free => "Free"
  }
  logger.write_string(label)
}

///|
/// Result returned by a computation's execution closure to the topology scheduler.
pub(all) enum Outcome {
  /// The host value changed; downstream observers of a memo should be notified.
  Changed
  /// The host value remained equal under its equality predicate.
  Same
  /// Execution raised an error; the topology captures it in the failure queue.
  Failed(Error)
}

///|
/// Lexical context frame linked on an owner node. `key` identifies the context,
/// `slot` points into the provider's external value table, and `release` reclaims
/// that slot when the originating owner is disposed or re-executed.
pub(all) struct Frame {
  parent : Frame?
  key : Int32
  slot : Int32
  origin : Int32
  release : () -> Unit
}

///|
/// Deferred execution state attached to a parked owner subtree.
priv struct Parking {
  mut guard_id : Int32
  mut parked : Bool
  deferred : Array[(Int32, Int32)]
}

///|
/// Internal arena slot reused in place across node lifecycles.
priv struct Node {
  mut kind : Kind
  mut generation : Int32
  mut state : Int32
  mut lazy_eval : Bool
  mut running : Bool
  mut track_cursor : Int32
  mut run : (() -> Outcome)?
  mut on_release : (() -> Unit)?
  mut updated_at : Int64
  mut queued_at : Int64
  src_id : Array[Int32]
  src_slot : Array[Int32]
  mut src_proj : Array[(() -> Bool)?]?
  mut src_seen : Map[Int32, Unit]?
  obs_id : Array[Int32]
  obs_slot : Array[Int32]
  mut obs_proj : Array[(() -> Bool)?]?
  mut owner : Int32
  mut owner_slot : Int32
  mut owned : Array[(Int32, Int32)]?
  mut cleanups : Array[() -> Unit]?
  mut context : Frame?
  mut parking : Parking?
  mut handle : Bool
  mut disposed : Bool
  mut failed : Bool
}

///|
fn Node::new(kind : Kind, generation : Int32) -> Node {
  {
    kind,
    generation,
    state: CLEAN,
    lazy_eval: false,
    running: false,
    track_cursor: 0,
    run: None,
    on_release: None,
    updated_at: -1L,
    queued_at: -1L,
    src_id: [],
    src_slot: [],
    src_proj: None,
    src_seen: None,
    obs_id: [],
    obs_slot: [],
    obs_proj: None,
    owner: NONE,
    owner_slot: -1,
    owned: None,
    cleanups: None,
    context: None,
    parking: None,
    handle: false,
    disposed: false,
    failed: false,
  }
}

///|
fn Node::reset(self : Node, kind : Kind, generation : Int32) -> Unit {
  self.kind = kind
  self.generation = generation
  self.state = CLEAN
  self.failed = false
  self.lazy_eval = false
  self.running = false
  self.track_cursor = 0
  self.run = None
  self.on_release = None
  self.updated_at = -1L
  self.queued_at = -1L
  self.src_id.clear()
  self.src_slot.clear()
  self.src_proj = None
  self.src_seen = None
  self.obs_id.clear()
  self.obs_slot.clear()
  self.obs_proj = None
  self.owner = NONE
  self.owner_slot = -1
  match self.owned {
    Some(o) => o.clear()
    None => ()
  }
  self.cleanups = None
  self.context = None
  self.parking = None
  self.handle = false
  self.disposed = false
}

///|
fn Node::is_computation(self : Node) -> Bool {
  self.kind is (Memo | Effect | UserEffect)
}

///|
fn Node::push_owned(self : Node, child : Int32, gen : Int32) -> Int32 {
  match self.owned {
    Some(o) => {
      o.push((child, gen))
      o.length() - 1
    }
    None => {
      self.owned = Some([(child, gen)])
      0
    }
  }
}

///|
fn Node::push_cleanup(self : Node, f : () -> Unit) -> Unit {
  match self.cleanups {
    Some(cs) => cs.push(f)
    None => self.cleanups = Some([f])
  }
}

///|
/// Snapshot of the active owner saved by `Topology::enter_owner` and restored by
/// `Topology::leave_owner`.
#derive(Eq, Debug)
pub(all) struct SavedOwner {
  id : Int32
  generation : Int32
}

///|
/// Value-free reactive topology arena and deterministic push-pull scheduler.
/// Host facades store typed values alongside node ids while `Topology` tracks
/// dependencies, ownership, parking, context frames, and glitch-free execution.
pub struct Topology {
  priv nodes : Array[Node]
  priv free : Array[Int32]
  priv mut listener : Int32
  priv mut owner : Int32
  priv mut updates : Array[(Int32, Int32)]?
  priv mut effects : Array[(Int32, Int32)]?
  priv mut exec : Int64
  priv mut runs : Int64
  priv failures : Array[(Int32, Error)]
  priv mut runaway : Bool
  priv mut parked_count : Int32
  priv dirty_stack : Array[Int32]
  priv ancestors_buf : Array[Int32]
  priv queue_pool : Array[Array[(Int32, Int32)]]
  priv mut on_schedule : (() -> Unit)?
  priv mut notified_in_round : Bool
  priv mut stats_evaluations : Int64
  priv mut stats_cache_hits : Int64
  priv mut stats_dirtyings : Int64
  priv mut stats_cleanings : Int64
  priv mut stats_projection_prunes : Int64
  priv mut stats_edge_reuses : Int64
  priv mut stats_edge_allocs : Int64
  priv mut stats_disposals : Int64
}
