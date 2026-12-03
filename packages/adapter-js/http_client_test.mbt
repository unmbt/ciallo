///|
async test "fetch_http_client performs real loopback GET, POST, and timeout against serve()" {
  let app = @core.App::App()
    .get("/ping", _ctx => @http.Response::text("pong-js"))
    .post("/echo", ctx => {
      let t = ctx.text()
      @http.Response::text("got:\{t}")
    })
    .get("/slow", _ctx => {
      @async.sleep(300)
      @http.Response::text("slow")
    })

  let srv = @ciallo_js.serve(app, host="127.0.0.1", port=0)
  defer @async.protect_from_cancel(() => srv.close())
  let base = "http://127.0.0.1:\{srv.port()}"
  let client = @ciallo_js.fetch_http_client(timeout_ms=5000)

  let r1 = @runtime.HttpClient::send(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/ping"),
  )
  inspect(r1.status, content="200")
  inspect(r1.body.read_all_text(), content="pong-js")

  let r2 = @runtime.HttpClient::send(
    client,
    @http.Request::Request(
      meth=@http.Method::Post,
      url="\{base}/echo",
      body=@http.Body::Text("hello"),
    ),
  )
  inspect(r2.status, content="200")
  inspect(r2.body.read_all_text(), content="got:hello")

  let fast = @ciallo_js.fetch_http_client(timeout_ms=40)
  try
    ignore(
      @runtime.HttpClient::send(
        fast,
        @http.Request::Request(meth=@http.Method::Get, url="\{base}/slow"),
      ),
    )
  catch {
    @runtime.RuntimeError::Timeout(_) => ()
    other => fail("expected Timeout, got \{Repr(other)}")
  } noraise {
    _ => fail("expected Timeout")
  }
}
