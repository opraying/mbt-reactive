/// - **Overlay**: higher-order — Layer-0 zero-dependency value-level secret redaction (`Redacted[T]`) and constant-time comparisons.

///|
/// Canonical placeholder string emitted by `Redacted::to_string` and `Show`.
pub let redacted_placeholder : String = "[redacted]"

///|
/// Opaque wrapper around a sensitive value preventing accidental plaintext leaks
/// to logs, string interpolation, debug dumps, or JSON serialization.
///
/// Every plaintext read requires an explicit `.expose()` or `.expose_map(...)`
/// call so a repository-wide grep for `.expose` audits all secret reads.
pub struct Redacted[T] {
  priv inner : T
}

///|
/// Wrap `value` inside an opaque `Redacted[T]` container.
pub fn[T] Redacted::new(value : T) -> Redacted[T] {
  { inner: value, }
}

///|
/// Explicitly unwrap the inner secret value (auditable via grep for `.expose`).
pub fn[T] Redacted::expose(self : Redacted[T]) -> T {
  self.inner
}

///|
/// Transform the inner secret via `f` without storing an implicit copy
/// (auditable via grep for `.expose`).
#locals(f)
pub fn[T, U] Redacted::expose_map(self : Redacted[T], f : (T) -> U) -> U {
  f(self.inner)
}

///|
/// Return whether a redacted string is empty without unwrapping its contents.
pub fn Redacted::is_empty(self : Redacted[String]) -> Bool {
  self.inner.length() == 0
}

///|
/// Safe string rendering — always returns `"[redacted]"`, never leaks `inner`.
pub fn[T] Redacted::to_string(self : Redacted[T]) -> String {
  let _ = self
  redacted_placeholder
}

///|
/// Render as a safe JSON string literal `"\"[redacted]\""`, never leaking `inner`.
pub fn[T] Redacted::to_json_string(self : Redacted[T]) -> String {
  let _ = self
  "\"[redacted]\""
}

///|
pub impl[T] Show for Redacted[T] with fn output(self, logger) {
  ignore(self)
  logger.write_string(redacted_placeholder)
}

///|
pub impl[T] Debug for Redacted[T] with fn to_repr(self) {
  let _ = self
  Repr(redacted_placeholder)
}

///|
pub impl[T : Eq] Eq for Redacted[T] with fn equal(self, other) {
  self.inner == other.inner
}

///|
/// Constant-time equality over byte slices: accumulates XOR across the full
/// shared length without early content-dependent exit.
pub fn ct_eq_bytes(a : BytesView, b : BytesView) -> Bool {
  let la = a.length()
  let lb = b.length()
  let mut diff = la ^ lb
  let n = if la < lb { la } else { lb }
  for i in 0..<n {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
/// Constant-time UTF-16 code-unit equality over two `Redacted[String]` values
/// without allocating a plaintext copy or exiting early on content mismatch.
pub fn ct_eq_str(a : Redacted[String], b : Redacted[String]) -> Bool {
  let sa = a.inner
  let sb = b.inner
  let la = sa.length()
  let lb = sb.length()
  let mut diff = la ^ lb
  let n = if la < lb { la } else { lb }
  for i in 0..<n {
    diff = diff | (sa[i].to_int() ^ sb[i].to_int())
  }
  diff == 0
}
