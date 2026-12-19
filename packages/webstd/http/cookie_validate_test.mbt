///|
test "R5 TASK-08: Cookie::validate and to_set_cookie_header_checked report exact RFC 6265bis errors" {
  let valid = @http.Cookie::Cookie(
    "__Host-sid",
    "abc123",
    options=@http.CookieOptions::CookieOptions(
      path="/",
      secure=true,
      http_only=true,
    ),
  )
  valid.validate()
  assert_true(
    valid.to_set_cookie_header_checked().has_prefix("__Host-sid=abc123"),
  )

  let bad_host = @http.Cookie::Cookie(
    "__Host-sid",
    "abc123",
    options=@http.CookieOptions::CookieOptions(path="/", secure=false),
  )
  let caught_prefix = try {
    bad_host.validate()
    false
  } catch {
    @http.CookieError::InvalidPrefix(name~, ..) => name == "__Host-sid"
    _ => false
  }
  assert_true(caught_prefix)

  let bad_name = @http.Cookie::Cookie("bad;name", "v")
  let caught_name = try {
    ignore(bad_name.to_set_cookie_header_checked())
    false
  } catch {
    @http.CookieError::InvalidName(_) => true
    _ => false
  }
  assert_true(caught_name)

  let bad_val = @http.Cookie::Cookie("sid", "a;b")
  let caught_chars = try {
    bad_val.validate()
    false
  } catch {
    @http.CookieError::ForbiddenChars(field~) => field == "value"
    _ => false
  }
  assert_true(caught_chars)
}
