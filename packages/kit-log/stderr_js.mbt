///|
extern "js" fn js_console_error(line : String) -> Unit =
  #| (line) => console.error(line)

///|
fn write_stderr_line(line : String) -> Unit {
  js_console_error(line)
}
