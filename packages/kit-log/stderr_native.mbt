///|
#borrow(data)
extern "c" fn ciallo_log_write_stderr(data : Bytes, len : Int32) -> Unit = "ciallo_log_write_stderr"

///|
fn write_stderr_line(line : String) -> Unit {
  let bytes = @utf8.encode(line)
  ciallo_log_write_stderr(bytes, bytes.length())
}
