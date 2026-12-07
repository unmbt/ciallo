///|
test "install_wasi_random and install_wasi_wall_clock are safe no-ops on non-wasm targets" {
  @ciallo_wasi.install_wasi_wall_clock()
  @ciallo_wasi.install_wasi_random()
  assert_eq(@ciallo_wasi.wasi_get_random_bytes(32).length(), 0)
}
