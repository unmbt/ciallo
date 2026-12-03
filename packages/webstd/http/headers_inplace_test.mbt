///|
test "Headers in-place set, multi-value replacement, remove, and case-insensitive lookup preserve order" {
  let h = @http.Headers::Headers(entries=[
    ("Content-Type", "application/json"),
    ("X-Custom", "v1"),
    ("x-custom", "v2"),
    ("Cache-Control", "no-cache"),
    ("X-Custom", "v3"),
  ])
  assert_eq(h.get("content-type"), Some("application/json"))
  assert_eq(h.get("CONTENT-TYPE"), Some("application/json"))
  assert_eq(h.get("x-custom"), Some("v1, v2, v3"))
  assert_eq(h.get_all("X-CUSTOM"), ["v1", "v2", "v3"])
  assert_true(h.has("Cache-Control"))

  // In-place set collapses duplicate keys at first occurrence and preserves relative order
  h.set("X-Custom", "single")
  assert_eq(h.get("x-custom"), Some("single"))
  assert_eq(h.entries(), [
    ("content-type", "application/json"),
    ("x-custom", "single"),
    ("cache-control", "no-cache"),
  ])

  // In-place remove compacts surviving entries
  h.remove("CONTENT-TYPE")
  assert_false(h.has("content-type"))
  assert_eq(h.entries(), [("x-custom", "single"), ("cache-control", "no-cache")])

  // try_set updates existing and appends new in-place
  h.try_set("x-custom", "updated")
  h.try_set("x-new", "added")
  assert_eq(h.entries(), [
    ("x-custom", "updated"),
    ("cache-control", "no-cache"),
    ("x-new", "added"),
  ])
}
