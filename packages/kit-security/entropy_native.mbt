///|
#borrow(buf)
extern "c" fn c_sec_random_fill(buf : FixedArray[Byte], len : Int32) -> Int32 = "ciallo_sec_random_fill"

///|
fn security_random_bytes(len : Int32) -> Bytes raise SecurityError {
  if len < 0 {
    raise SecurityError::CryptoFailure("invalid random byte length")
  }
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  if c_sec_random_fill(buf, len) != 1 {
    raise SecurityError::CryptoFailure("OS CSPRNG unavailable")
  }
  Bytes::from_array(buf)
}
