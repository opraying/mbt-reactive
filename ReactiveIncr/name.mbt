/// - **Overlay**: stdlib-traits — Structural names (`Name`) for nominal incremental memoization and namespaces.

///|
/// Structural name identifying a nominal memoization entry or namespace path.
/// Acyclic: pure inductive immutable ADT with only Int32, String, and Name children.
#unsafe_cycle_free
#derive(Eq, Hash, Debug)
pub(all) enum Name {
  Unit
  Int(Int32)
  Text(String)
  Pair(Name, Name)
  Left(Name)
  Right(Name)
}

///|
/// Return the root unit name.
pub fn name_unit() -> Name {
  Unit
}

///|
/// Construct a `Name` from an integer identifier.
pub fn name_of_int(value : Int32) -> Name {
  Int(value)
}

///|
/// Construct a `Name` from a string identifier.
pub fn name_of_string(value : String) -> Name {
  Text(value)
}

///|
/// Combine two names into an ordered pair name.
pub fn name_pair(left : Name, right : Name) -> Name {
  Pair(left, right)
}

///|
/// Fork `name` into two disjoint child names `(Left(name), Right(name))`.
pub fn name_fork(name : Name) -> (Name, Name) {
  (Left(name), Right(name))
}

///|
/// Fork `name` into three mutually disjoint child names.
pub fn name_fork3(name : Name) -> (Name, Name, Name) {
  let (a, rest) = name_fork(name)
  let (b, c) = name_fork(rest)
  (a, b, c)
}

///|
/// Fork `name` into four mutually disjoint child names.
pub fn name_fork4(name : Name) -> (Name, Name, Name, Name) {
  let (a, rest) = name_fork(name)
  let (b, c, d) = name_fork3(rest)
  (a, b, c, d)
}

///|
pub extend Name with Eq::{equal, not_equal}

///|
pub extend Name with Hash::{hash, hash_combine}

///|
pub extend Name with Debug::{to_repr}
