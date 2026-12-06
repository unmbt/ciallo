///|
test "cabi_realloc allocates aligned linear memory, preserves bytes on grow, and reclaims scratch" {
  let saved = cabi_scratch_save()
  let p1 = cabi_realloc(0, 0, 8, 16)
  assert_true(p1 > 0)
  assert_eq(p1 % 8, 0)
  wasm_store8(p1, 0x41)
  wasm_store8(p1 + 1, 0x42)
  let p2 = cabi_realloc(p1, 16, 4, 32)
  assert_true(p2 > p1)
  assert_eq(p2 % 4, 0)
  assert_eq(wasm_load8_u(p2), 0x41)
  assert_eq(wasm_load8_u(p2 + 1), 0x42)
  // Rewinding scratch reuses linear memory instead of leaking across calls
  cabi_scratch_restore(saved)
  let before = cabi_arena_cursor.val
  let p3 = cabi_alloc(64, 8)
  assert_true(p3 >= before)
  cabi_scratch_restore((before, cabi_arena_limit.val))
  assert_eq(cabi_arena_cursor.val, before)
}
