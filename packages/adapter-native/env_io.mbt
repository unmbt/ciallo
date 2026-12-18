///|
/// Reads all environment variables of the current native process.
pub fn read_process_env() -> Map[String, String] {
  @env.get_env_vars()
}

///|
/// Reads a UTF-8 text file at `path`, returning `None` when the file does not exist.
/// Other filesystem errors (e.g., permission denied, directory path, invalid UTF-8) are raised
/// as `@runtime.RuntimeError::IoFailure`.
pub async fn read_optional_text_file(
  path : StringView,
) -> String? raise @runtime.RuntimeError {
  let exists = @fs.exists(path) catch {
    err =>
      raise @runtime.RuntimeError::IoFailure("failed to stat '\{path}': \{err}")
  }
  if !exists {
    return None
  }
  let text = @fs.read_text(path) catch {
    err =>
      raise @runtime.RuntimeError::IoFailure("failed to read '\{path}': \{err}")
  }
  Some(text)
}
