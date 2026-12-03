///|
extern "c" fn c_id_random_u64() -> UInt64 = "ciallo_id_random_u64"

///|
fn host_random_u64() -> UInt64 {
  let v = c_id_random_u64()
  if v == 0UL {
    0x9e3779b97f4a7c15UL
  } else {
    v
  }
}
