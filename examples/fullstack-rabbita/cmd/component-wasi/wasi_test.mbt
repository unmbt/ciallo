///|
async test "TASK-6.1 (wasm WASI P2): Rabbita SSR HTML and JSON API over WasiIncomingHandler" {
  let handler = @wasi_demo.build_wasi_handler()
  let out = @ciallo_wasi.WasiResponseOutparam::WasiResponseOutparam()
  handler.handle(
    @ciallo_wasi.WasiIncomingRequest::WasiIncomingRequest(
      meth=@ciallo_wasi.WasiMethod::Get,
      scheme=@ciallo_wasi.WasiScheme::Https,
      authority="rabbita.wasi.test",
      path_with_query="/",
    ),
    out,
  )
  let resp = match out.take() {
    Some(Ok(r)) => r
    _ => abort("expected Ok WasiOutgoingResponse")
  }
  assert_eq(resp.status_code, 200)
  let html = resp.body_text()
  assert_true(html.contains("<!DOCTYPE html>"))
  assert_true(html.contains("Zero-QuickJS Rabbita SSR"))
  assert_true(html.contains("__ciallo_rabbita_state__"))

  let api_out = @ciallo_wasi.WasiResponseOutparam::WasiResponseOutparam()
  handler.handle(
    @ciallo_wasi.WasiIncomingRequest::WasiIncomingRequest(
      meth=@ciallo_wasi.WasiMethod::Get,
      scheme=@ciallo_wasi.WasiScheme::Https,
      authority="rabbita.wasi.test",
      path_with_query="/api/articles",
    ),
    api_out,
  )
  let api_resp = match api_out.take() {
    Some(Ok(r)) => r
    _ => abort("expected Ok API WasiOutgoingResponse")
  }
  assert_eq(api_resp.status_code, 200)
  assert_true(api_resp.body_text().contains("Zero-QuickJS Rabbita SSR"))
}
