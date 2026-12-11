///|
/// Unit tests for `Redacted[T]`, `ct_eq_bytes`, and `ct_eq_str`.

///|
#derive(Eq, Debug)
priv struct RedactedAuthRecord {
  user : String
  token : @Reactive.Redacted[String]
}

///|
test "Redacted[T]: Show, to_string, debug, and to_json_string never leak secret" {
  let raw = "sk_live_top_secret_12345"
  let secret = @Reactive.Redacted::new(raw)
  assert_eq(secret.to_string(), "[redacted]")
  assert_eq("\{secret}", "[redacted]")
  assert_eq(secret.to_json_string(), "\"[redacted]\"")

  let rec : RedactedAuthRecord = { user: "alice", token: secret, }
  let dbg = Debug::to_repr(rec).to_string()
  assert_false(dbg.contains(raw))
  assert_true(dbg.contains("[redacted]"))

  assert_eq(secret.expose(), raw)
  assert_false(secret.is_empty())
  assert_true(@Reactive.Redacted::new("").is_empty())
}

///|
test "Redacted[T]: expose_map and Eq on composite records" {
  let secret = @Reactive.Redacted::new("abc-secret")
  let len = secret.expose_map(s => s.length())
  assert_eq(len, 10)
  let prefixed = secret.expose_map(s => @Reactive.Redacted::new("hdr:" + s))
  assert_eq(prefixed.to_string(), "[redacted]")
  assert_eq(prefixed.expose(), "hdr:abc-secret")

  let a : RedactedAuthRecord = {
    user: "bob",
    token: @Reactive.Redacted::new("tok-1"),
  }
  let b : RedactedAuthRecord = {
    user: "bob",
    token: @Reactive.Redacted::new("tok-1"),
  }
  let c : RedactedAuthRecord = {
    user: "bob",
    token: @Reactive.Redacted::new("tok-2"),
  }
  assert_eq(a, b)
  assert_not_eq(a, c)
}

///|
test "ct_eq_bytes and ct_eq_str handle equal, diff-length, prefix, empty, and UTF-8" {
  // ct_eq_bytes
  let b1 = b"0123456789"
  let b2 = b"0123456789"
  let b3 = b"0123456780"
  let b_prefix = b"012345"
  let b_empty = b""
  assert_true(@Reactive.ct_eq_bytes(b1[:], b2[:]))
  assert_false(@Reactive.ct_eq_bytes(b1[:], b3[:]))
  assert_false(@Reactive.ct_eq_bytes(b1[:], b_prefix[:]))
  assert_false(@Reactive.ct_eq_bytes(b_prefix[:], b1[:]))
  assert_true(@Reactive.ct_eq_bytes(b_empty[:], b_empty[:]))
  assert_false(@Reactive.ct_eq_bytes(b_empty[:], b_prefix[:]))
  assert_true(@Reactive.ct_eq_bytes(b"\x00\xff\x80"[:], b"\x00\xff\x80"[:]))
  assert_false(@Reactive.ct_eq_bytes(b"\x00\xff\x80"[:], b"\x00\xff\x81"[:]))

  // ct_eq_str (including UTF-8 / multi-byte / emoji and prefix cases)
  let s1 = @Reactive.Redacted::new("token-αβγ-🔑")
  let s2 = @Reactive.Redacted::new("token-αβγ-🔑")
  let s3 = @Reactive.Redacted::new("token-αβγ-🔓")
  let s_prefix = @Reactive.Redacted::new("token-αβγ")
  let s_empty = @Reactive.Redacted::new("")
  assert_true(@Reactive.ct_eq_str(s1, s2))
  assert_false(@Reactive.ct_eq_str(s1, s3))
  assert_false(@Reactive.ct_eq_str(s1, s_prefix))
  assert_false(@Reactive.ct_eq_str(s_prefix, s1))
  assert_true(@Reactive.ct_eq_str(s_empty, s_empty))
  assert_false(@Reactive.ct_eq_str(s_empty, s_prefix))
}
