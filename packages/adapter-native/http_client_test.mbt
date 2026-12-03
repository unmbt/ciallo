///|
async test "native_http_client performs real loopback GET, POST, redirect, and timeout" {
  let app = @core.App::App()
    .get("/hello", _ctx => @http.Response::text("hi from native server"))
    .post("/echo", ctx => {
      let body = ctx.text()
      @http.Response::text("echo:\{body}")
    })
    .get("/old", _ctx => @http.Response::redirect("/hello", status=302))
    .get("/slow", _ctx => {
      @async.sleep(300)
      @http.Response::text("too late")
    })

  let ready_port : Ref[Int32] = { val: 0, }
  let ready_cond = @async.Cond::Cond()

  @async.with_task_group(group => {
    let server_task = group.spawn(() => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          ready_port.val = p
          ready_cond.broadcast()
        },
      )
    })
    while ready_port.val == 0 {
      ready_cond.wait()
    }
    let base = "http://127.0.0.1:\{ready_port.val}"
    let client = @ciallo_native.native_http_client(timeout_ms=5000)

    // GET
    let r1 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/hello"),
    )
    inspect(r1.status, content="200")
    inspect(r1.body.read_all_text(), content="hi from native server")

    // POST
    let r2 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(
        meth=@http.Method::Post,
        url="\{base}/echo",
        body=@http.Body::Text("payload"),
      ),
    )
    inspect(r2.status, content="200")
    inspect(r2.body.read_all_text(), content="echo:payload")

    // Redirect 302 -> /hello
    let r3 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/old"),
    )
    inspect(r3.status, content="200")
    inspect(r3.body.read_all_text(), content="hi from native server")

    // Timeout enforcement
    let fast_client = @ciallo_native.native_http_client(timeout_ms=50)
    try
      ignore(
        @runtime.HttpClient::send(
          fast_client,
          @http.Request::Request(meth=@http.Method::Get, url="\{base}/slow"),
        ),
      )
    catch {
      @runtime.RuntimeError::Timeout(_) => ()
      other => fail("expected Timeout, got \{Repr(other)}")
    } noraise {
      _ => fail("expected timeout error")
    }

    server_task.cancel()
  })
}
