///|
let wasm_entropy_counter : Ref[UInt64] = { val: 0x9e3779b97f4a7c15UL, }

///|
fn host_random_u64() -> UInt64 {
  let mut z = wasm_entropy_counter.val + 0x9e3779b97f4a7c15UL
  wasm_entropy_counter.val = z
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  let out = z ^ (z >> 31)
  if out == 0UL {
    0x9e3779b97f4a7c15UL
  } else {
    out
  }
}
