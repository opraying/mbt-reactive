/// - **Overlay**: stdlib-traits — Saturating 64-bit runtime telemetry (`Stats`) and detached topology snapshots (`NodeInfo`).

///|
#inline
fn sat_inc(value : Int64) -> Int64 {
  @ReactiveKernel.counter_sat_inc(value)
}

///|
/// Cumulative saturating 64-bit runtime statistics for a reactive topology.
/// Acyclic: holds only scalar counters.
#unsafe_cycle_free
#derive(Eq, Debug)
pub struct Stats {
  active_nodes : Int32
  total_slots : Int32
  evaluations : Int64
  cache_hits : Int64
  dirtyings : Int64
  cleanings : Int64
  projection_prunes : Int64
  edge_reuses : Int64
  edge_allocs : Int64
  disposals : Int64
}

///|
pub extend Stats with Eq::{equal, not_equal}

///|
pub extend Stats with Debug::{to_repr}

///|
pub impl Show for Stats with fn output(self, logger) {
  logger.write_string("Stats(active=")
  logger.write_string(self.active_nodes.to_string())
  logger.write_string(", slots=")
  logger.write_string(self.total_slots.to_string())
  logger.write_string(", evals=")
  logger.write_string(self.evaluations.to_string())
  logger.write_string(", hits=")
  logger.write_string(self.cache_hits.to_string())
  logger.write_string(", prunes=")
  logger.write_string(self.projection_prunes.to_string())
  logger.write_string(")")
}

///|
/// Detached metadata snapshot of a single live or disposed non-free node.
/// `dependencies` preserves exact observation order.
/// Acyclic: holds only scalars, Kind enum, and `Array[Int32]`.
#unsafe_cycle_free
#derive(Eq, Debug)
pub struct NodeInfo {
  id : Int32
  kind : Kind
  lazy_eval : Bool
  state : Int32
  owner : Int32
  observer_count : Int32
  dependencies : Array[Int32]
  disposed : Bool
  parked : Bool
}

///|
pub extend NodeInfo with Eq::{equal, not_equal}

///|
pub extend NodeInfo with Debug::{to_repr}

///|
/// Return the current runtime statistics of this topology.
pub fn Topology::stats(self : Topology) -> Stats {
  let (active_nodes, total_slots) = self.slots()
  {
    active_nodes,
    total_slots,
    evaluations: self.stats_evaluations,
    cache_hits: self.stats_cache_hits,
    dirtyings: self.stats_dirtyings,
    cleanings: self.stats_cleanings,
    projection_prunes: self.stats_projection_prunes,
    edge_reuses: self.stats_edge_reuses,
    edge_allocs: self.stats_edge_allocs,
    disposals: self.stats_disposals,
  }
}

///|
/// Reset all cumulative event counters on this topology to zero.
pub fn Topology::reset_stats(self : Topology) -> Unit {
  self.stats_evaluations = 0L
  self.stats_cache_hits = 0L
  self.stats_dirtyings = 0L
  self.stats_cleanings = 0L
  self.stats_projection_prunes = 0L
  self.stats_edge_reuses = 0L
  self.stats_edge_allocs = 0L
  self.stats_disposals = 0L
}

///|
/// Return a detached snapshot of every non-free node in this topology.
pub fn Topology::snapshot(self : Topology) -> Array[NodeInfo] {
  let out : Array[NodeInfo] = []
  for id in 0..<self.nodes.length() {
    let n = self.nodes[id]
    if n.kind == Free {
      continue
    }
    let parked = match n.parking {
      Some(p) => p.parked
      None => false
    }
    out.push({
      id,
      kind: n.kind,
      lazy_eval: n.is_lazy_eval(),
      state: n.state,
      owner: n.owner,
      observer_count: n.obs.length(),
      dependencies: n.src.map(e => e.node),
      disposed: n.is_disposed(),
      parked,
    })
  }
  out
}
