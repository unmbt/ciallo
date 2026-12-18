///|
async test "JS env_io reads process env and optional UTF-8 text files via dynamic node:fs/promises" {
  let vars = @ciallo_js.read_process_env()
  assert_true(!vars.is_empty())

  // Missing file returns None
  let missing = @ciallo_js.read_optional_text_file(
    "__ciallo_definitely_missing_file_12345.env",
  )
  assert_eq(missing, None)

  // Existing file returns Some(content)
  let existing = match @ciallo_js.read_optional_text_file("moon.work") {
    Some(s) => s
    None =>
      @ciallo_js.read_optional_text_file("moon.mod").unwrap_or_else(() => "")
  }
  assert_true(!existing.is_empty())

  // Reading a directory raises RuntimeError::IoFailure rather than returning None
  let mut got_io_error = false
  ignore(@ciallo_js.read_optional_text_file(".")) catch {
    @runtime.RuntimeError::IoFailure(_) => got_io_error = true
    _ => ()
  }
  assert_true(got_io_error)
}
