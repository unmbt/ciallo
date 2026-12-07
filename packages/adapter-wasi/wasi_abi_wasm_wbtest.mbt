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

///|
test "cabi_decode_future_response_state decodes 56-byte WASI HTTP P2 Canonical ABI layout" {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(56, 8)

  // Pending: option tag = 0
  wasm_store8(retptr, 0)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::Pending,
  )

  // AlreadyConsumed: option tag = 1, outer result tag = 1
  wasm_store8(retptr, 1)
  wasm_store8(retptr + 8, 1)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::AlreadyConsumed,
  )

  // ReadyOk(handle = 42): option = 1, outer = 0, inner = 0, handle at +24
  wasm_store8(retptr, 1)
  wasm_store8(retptr + 8, 0)
  wasm_store8(retptr + 16, 0)
  wasm_store32(retptr + 24, 42)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::ReadyOk(WasiHandle(42)),
  )

  // ReadyErr(ConnectionTimeout = tag 8): option = 1, outer = 0, inner = 1, err tag at +24
  wasm_store8(retptr, 1)
  wasm_store8(retptr + 8, 0)
  wasm_store8(retptr + 16, 1)
  wasm_store8(retptr + 24, 8)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::ReadyErr(WasiErrorCode::ConnectionTimeout),
  )

  // ReadyErr(HTTP-response-timeout = tag 33) -> ConnectionTimeout
  wasm_store8(retptr + 24, 33)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::ReadyErr(WasiErrorCode::ConnectionTimeout),
  )

  // ReadyErr(destination-IP-unroutable = tag 5) -> NOT ConnectionTimeout
  wasm_store8(retptr + 24, 5)
  assert_eq(
    cabi_decode_future_response_state(retptr),
    WasiFutureResponseState::ReadyErr(
      WasiErrorCode::InternalError("wasi:http error-code tag 5"),
    ),
  )
}
