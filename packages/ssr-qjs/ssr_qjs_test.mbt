///|
async test "REQ-SSR-06: ESM modules, host-accelerated WinterTC APIs, cookies, and rom_data embedded bytecode" {
  let helper_js =
    #|export function formatBadge(name, digestHex) {
    #|  return `<span data-hash="${digestHex.slice(0, 8)}">${name}</span>`;
    #|}
  let entry_js =
    #|import { formatBadge } from "./helper.mjs";
    #|
    #|function toHex(buf) {
    #|  return Array.from(new Uint8Array(buf), b => b.toString(16).padStart(2, "0")).join("");
    #|}
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    const name = url.searchParams.get("name") || "world";
    #|    const encoded = new TextEncoder().encode(name);
    #|    const decoded = new TextDecoder().decode(encoded);
    #|    const digest = await crypto.subtle.digest("SHA-256", encoded);
    #|    const key = await crypto.subtle.importKey("raw", new TextEncoder().encode("k"), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
    #|    const sig = await crypto.subtle.sign("HMAC", key, encoded);
    #|    const verified = await crypto.subtle.verify("HMAC", key, sig, encoded);
    #|    const uuid = crypto.randomUUID();
    #|    const rnd = new Uint8Array(8);
    #|    crypto.getRandomValues(rnd);
    #|    const b64 = atob(btoa("ciallo"));
    #|    const headers = new Headers({ "content-type": "text/html; charset=utf-8", "x-verified": String(verified), "x-b64": b64, "x-uuid-len": String(uuid.length) });
    #|    headers.append("set-cookie", "a=1; Path=/; HttpOnly");
    #|    headers.append("set-cookie", "b=2; Path=/");
    #|    return new Response(`<html>${formatBadge(decoded, toHex(digest))}</html>`, { status: 200, headers });
    #|  }
    #|};

  let modules : Map[String, String] = Map([
    ("/entry.mjs", entry_js),
    ("/helper.mjs", helper_js),
  ])

  // 1. Source ESM mode
  let src_engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules~,
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=1),
  )
  assert_eq(src_engine.engine_name(), "quickjs")
  src_engine.on_start()
  assert_eq(src_engine.pool_stats().idle, 1)

  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=src_engine),
  )
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/page?name=Ciallo"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("x-verified"), Some("true"))
  assert_eq(resp.headers.get("x-b64"), Some("ciallo"))
  assert_eq(resp.headers.get("x-uuid-len"), Some("36"))
  assert_eq(resp.cookies.length(), 2)
  assert_eq(resp.cookies[0].name, "a")
  assert_eq(resp.cookies[1].name, "b")
  let html = resp.body.read_all_text()
  assert_true(html.contains("Ciallo</span></html>"))
  assert_eq(src_engine.pool_stats().in_use, 0)
  let health = src_engine.check()
  assert_eq(health.ok, true)
  src_engine.on_stop()
  assert_eq(src_engine.pool_stats().closed, true)
  assert_eq(src_engine.check().ok, false)

  // 2. Compiled EmbeddedQjsBundle (`rom_data=true`) mode across multiple workers
  let bundle = @ssr_qjs.compile_esm_bundle(
    entry_specifier="/entry.mjs",
    modules~,
  )
  let emb_engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle~,
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=2),
  )
  emb_engine.on_start()
  defer @async.protect_from_cancel(() => emb_engine.on_stop())
  let emb_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=emb_engine),
  )
  let emb_resp = emb_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/page?name=Embedded"),
  )
  assert_eq(emb_resp.status, 200)
  assert_true(emb_resp.body.read_all_text().contains("Embedded</span></html>"))
  assert_eq(emb_engine.pool_stats().in_use, 0)
}

///|
async test "REQ-SSR-06: Promise.all concurrent loopback_fetch fan-out and external fetch gate" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/ext-test") {
    #|      try {
    #|        const r = await fetch("https://external.example/data");
    #|        return Response.json({ ok: true, status: r.status, body: await r.text() });
    #|      } catch (e) {
    #|        return Response.json({ ok: false, error: String(e.message) }, { status: 403 });
    #|      }
    #|    }
    #|    const [a, b] = await Promise.all([
    #|      fetch("http://ciallo.internal/api/a").then(r => r.json()),
    #|      fetch("/api/b").then(r => r.json()),
    #|    ]);
    #|    return Response.json({ a, b });
    #|  }
    #|};

  let engine_locked = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=2,
      min_idle=0,
      allow_external_fetch=false,
    ),
  )
  defer @async.protect_from_cancel(() => engine_locked.on_stop())

  let app = @core.App::App()
    .get("/api/a", ctx => {
      @async.sleep(30)
      @http.Response::json({
        "from": "a",
        "auth": ctx.request().header("authorization").unwrap_or("none"),
      })
    })
    .get("/api/b", ctx => {
      @async.sleep(30)
      @http.Response::json({
        "from": "b",
        "cookie": ctx.request().header("cookie").unwrap_or("none"),
      })
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine=engine_locked))

  let h = @http.Headers::Headers()
  h.set("authorization", "Bearer tok-1")
  h.set("cookie", "sid=xyz")
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/combo", headers=h),
  )
  assert_eq(resp.status, 200)
  let parsed = @json.parse(resp.body.read_all_text())
  assert_eq(
    parsed,
    Json::object({
      "a": Json::object({
        "from": Json::string("a"),
        "auth": Json::string("Bearer tok-1"),
      }),
      "b": Json::object({
        "from": Json::string("b"),
        "cookie": Json::string("sid=xyz"),
      }),
    }),
  )

  // External fetch blocked when allow_external_fetch=false
  let r_blocked = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ext-test"),
  )
  assert_eq(r_blocked.status, 403)
  assert_true(r_blocked.body.read_all_text().contains("disabled"))

  // External fetch succeeds when allow_external_fetch=true + MockHttpClient
  let mock_client = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text("ext-payload", status=200)
  })
  let engine_ext = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=2,
      min_idle=0,
      allow_external_fetch=true,
    ),
    external_http_client=mock_client,
  )
  defer @async.protect_from_cancel(() => engine_ext.on_stop())
  let app_ext = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=engine_ext),
  )
  let r_ext = app_ext.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ext-test"),
  )
  assert_eq(r_ext.status, 200)
  assert_true(r_ext.body.read_all_text().contains("ext-payload"))
}

///|
async test "REQ-SSR-06 / DOD-2: 20 concurrent requests with AsyncLocalStorage have zero cross-request leakage" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const reqId = req.headers.get("x-req-id") || "missing";
    #|    return als.run({ reqId }, async () => {
    #|      const before = als.getStore().reqId;
    #|      const r = await fetch(`http://ciallo.internal/api/echo?id=${encodeURIComponent(reqId)}`);
    #|      const data = await r.json();
    #|      const after = als.getStore().reqId;
    #|      return Response.json({ before, echoed: data.id, after });
    #|    });
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=4, min_idle=2),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/echo", ctx => {
      let id = ctx.request().url.query_first("id").unwrap_or("none")
      @async.sleep(5)
      @http.Response::json({ "id": id })
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  let results : Array[(Int32, String)] = Array::make(20, (0, ""))
  @async.with_task_group(group => {
    for i in 0..<20 {
      let idx = i
      ignore(
        group.spawn(() => {
          let h = @http.Headers::Headers()
          h.set("x-req-id", "req-\{idx}")
          let resp = app.fetch(
            @http.Request::Request(
              meth=@http.Method::Get,
              url="/als",
              headers=h,
            ),
          )
          let body = resp.body.read_all_text()
          results[idx] = (resp.status, body)
        }),
      )
    }
  })

  for i in 0..<20 {
    let (status, body) = results[i]
    assert_eq(status, 200)
    let expected = "req-\{i}"
    assert_eq(
      @json.parse(body),
      Json::object({
        "before": Json::string(expected),
        "echoed": Json::string(expected),
        "after": Json::string(expected),
      }),
    )
  }
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "REQ-SSR-06 / DOD-2: Streaming SSR with 20 concurrent requests and half mid-stream cancels leaks zero leases" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const reqId = req.headers.get("x-req-id") || "none";
    #|    return als.run({ reqId }, () => {
    #|      let count = 0;
    #|      const stream = new ReadableStream({
    #|        pull(controller) {
    #|          if (req.signal.aborted) {
    #|            controller.close();
    #|            return;
    #|          }
    #|          if (count >= 5) {
    #|            controller.close();
    #|            return;
    #|          }
    #|          const step = count++;
    #|          return new Promise((resolve) => {
    #|            setTimeout(() => {
    #|              if (!req.signal.aborted) {
    #|                const store = als.getStore();
    #|                controller.enqueue(`${store.reqId}:${step}|`);
    #|              }
    #|              resolve();
    #|            }, 5);
    #|          });
    #|        }
    #|      });
    #|      return new Response(stream, {
    #|        status: 200,
    #|        headers: { "content-type": "text/html; charset=utf-8" }
    #|      });
    #|    });
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=4,
      min_idle=1,
      acquire_timeout_ms=4000,
    ),
  )

  let app = @core.App::App()
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))
    .register_lifecycle(engine)

  @async.with_task_group(bg => {
    app.start_lifecycles(group=bg)
    defer @async.protect_from_cancel(() => app.stop_lifecycles())

    let full_bodies : Array[String] = Array::make(20, "")
    @async.with_task_group(group => {
      for i in 0..<20 {
        let idx = i
        ignore(
          group.spawn(() => {
            let h = @http.Headers::Headers()
            h.set("x-req-id", "s-\{idx}")
            let resp = app.fetch(
              @http.Request::Request(
                meth=@http.Method::Get,
                url="/stream",
                headers=h,
              ),
            )
            assert_eq(resp.status, 200)
            match resp.body {
              @http.Body::Stream(stream) =>
                if idx % 2 == 0 {
                  // Complete reader: consume all 5 chunks
                  let sb = StringBuilder()
                  while (stream.next_chunk)() is Some(chunk) {
                    sb.write_string(@utf8.decode_lossy(chunk))
                  }
                  full_bodies[idx] = sb.to_string()
                } else {
                  // Half of clients disconnect mid-stream after 1 chunk
                  let first = (stream.next_chunk)()
                  assert_true(first is Some(_))
                  (stream.cancel)("client disconnected mid-stream")
                  full_bodies[idx] = "CANCELLED"
                }
              _ => abort("expected Body::Stream for ReadableStream response")
            }
          }),
        )
      }
    })

    // Allow background release loop to reclaim the final cancelled leases
    @async.sleep(30)
    assert_eq(engine.pool_stats().in_use, 0)

    for i in 0..<20 {
      if i % 2 == 0 {
        assert_eq(
          full_bodies[i],
          "s-\{i}:0|s-\{i}:1|s-\{i}:2|s-\{i}:3|s-\{i}:4|",
        )
      } else {
        assert_eq(full_bodies[i], "CANCELLED")
      }
    }

    // Verify subsequent healthy streaming request succeeds after tainted workers were recycled
    let h_after = @http.Headers::Headers()
    h_after.set("x-req-id", "after")
    let resp_after = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="/stream",
        headers=h_after,
      ),
    )
    assert_eq(resp_after.status, 200)
    assert_eq(
      resp_after.body.read_all_text(),
      "after:0|after:1|after:2|after:3|after:4|",
    )
    assert_eq(engine.pool_stats().in_use, 0)
  })
}

///|
async test "REQ-SSR-06 / DOD-3: sandbox self-heals from infinite loop, OOM, self-recursion 508, and uncaught JS errors" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/loop") {
    #|      while (true) {}
    #|    }
    #|    if (url.pathname === "/oom") {
    #|      const big = new Uint8Array(128 * 1024 * 1024);
    #|      return new Response(String(big.byteLength));
    #|    }
    #|    if (url.pathname === "/oom-arr") {
    #|      const big = new Array(1e8).fill(1);
    #|      return new Response(String(big.length));
    #|    }
    #|    if (url.pathname === "/self") {
    #|      const r = await fetch("http://ciallo.internal/self");
    #|      return new Response(await r.text(), {
    #|        status: r.status,
    #|        headers: { "content-type": r.headers.get("content-type") || "application/problem+json; charset=utf-8" }
    #|      });
    #|    }
    #|    if (url.pathname === "/throw") {
    #|      throw new Error("boom-from-js");
    #|    }
    #|    return new Response("healthy-ok", { status: 200 });
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=6,
      min_idle=0,
      max_cpu_slice_ms=100,
      max_render_wall_ms=1500,
      max_memory_bytes=16_777_216L,
    ),
  )
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      options=@ssr.SsrOptions::SsrOptions(max_loopback_depth=4),
    ),
  )

  // 1. Infinite loop aborted within CPU slice -> 504 SSR_RENDER_TIMEOUT, then recovers
  let r_loop = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/loop"),
  )
  assert_eq(r_loop.status, 504)
  assert_eq(engine.pool_stats().in_use, 0)

  let r_ok1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_ok1.status, 200)
  assert_eq(r_ok1.body.read_all_text(), "healthy-ok")

  // 2. OOM (128 MiB Uint8Array & new Array(1e8) under 16 MiB limit) -> 503, then recovers
  let r_oom = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/oom"),
  )
  assert_eq(r_oom.status, 503)
  assert_eq(engine.pool_stats().in_use, 0)

  let r_oom_arr = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/oom-arr"),
  )
  assert_eq(r_oom_arr.status, 503)
  assert_eq(engine.pool_stats().in_use, 0)

  let r_ok2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_ok2.status, 200)
  assert_eq(r_ok2.body.read_all_text(), "healthy-ok")

  // 3. Self-recursion -> 508 Loop Detected ProblemDetails at depth 4, then recovers
  let r_self = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/self"),
  )
  assert_eq(r_self.status, 508)
  assert_true(r_self.body.read_all_text().contains("LOOPBACK_DEPTH_EXCEEDED"))
  assert_eq(engine.pool_stats().in_use, 0)

  // 4. Uncaught JS exception -> 500 redacted in debug=false, worker stays reusable
  let r_throw = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/throw"),
  )
  assert_eq(r_throw.status, 500)
  assert_false(r_throw.body.read_all_text().contains("boom-from-js"))
  assert_eq(engine.pool_stats().in_use, 0)

  let r_ok3 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_ok3.status, 200)
  assert_eq(r_ok3.body.read_all_text(), "healthy-ok")
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "REQ-SSR-06: TransformStream pipeThrough and standalone streaming cancel fallback via exec_ctx.wait_until" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/transform") {
    #|      const src = new ReadableStream({
    #|        start(controller) {
    #|          controller.enqueue("hello ");
    #|          controller.enqueue("ciallo");
    #|          controller.close();
    #|        }
    #|      });
    #|      const upper = new TransformStream({
    #|        transform(chunk, controller) {
    #|          const text = new TextDecoder().decode(chunk).toUpperCase();
    #|          controller.enqueue(new TextEncoder().encode(text));
    #|        },
    #|        flush(controller) {
    #|          controller.enqueue(new TextEncoder().encode("!"));
    #|        }
    #|      });
    #|      return new Response(src.pipeThrough(upper), {
    #|        headers: { "content-type": "text/plain; charset=utf-8" }
    #|      });
    #|    }
    #|    const slow = new ReadableStream({
    #|      pull(controller) {
    #|        return new Promise((resolve) => {
    #|          setTimeout(() => {
    #|            if (!req.signal.aborted) controller.enqueue("chunk");
    #|            resolve();
    #|          }, 10);
    #|        });
    #|      }
    #|    });
    #|    return new Response(slow);
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=0),
  )
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. TransformStream pipeThrough
  let r_tx = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/transform"),
  )
  assert_eq(r_tx.status, 200)
  assert_eq(r_tx.body.read_all_text(), "HELLO CIALLO!")
  assert_eq(engine.pool_stats().in_use, 0)

  // 2. Standalone streaming cancel without Lifecycle: exec_ctx.wait_until + drain_background releases lease
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let r_slow = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/slow"),
    exec_ctx~,
  )
  assert_eq(r_slow.status, 200)
  match r_slow.body {
    @http.Body::Stream(stream) => {
      let c1 = (stream.next_chunk)()
      assert_true(c1 is Some(_))
      assert_eq(engine.pool_stats().in_use, 1)
      (stream.cancel)("standalone disconnect")
    }
    _ => abort("expected Body::Stream")
  }
  exec_ctx.drain_background()
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "REQ-SSR-06 / P0-1: stream.cancel() while next_chunk() is suspended awaiting I/O/timer never crashes or leaks" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const stream = new ReadableStream({
    #|      async pull(controller) {
    #|        const r = await fetch("http://ciallo.internal/api/slow");
    #|        if (!req.signal.aborted) {
    #|          controller.enqueue(await r.text());
    #|        }
    #|      }
    #|    });
    #|    return new Response(stream);
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=1),
  )
  let app = @core.App::App()
    .get("/api/slow", _ctx => {
      @async.sleep(80)
      @http.Response::text("slow-chunk")
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))
    .register_lifecycle(engine)

  @async.with_task_group(bg => {
    app.start_lifecycles(group=bg)
    defer @async.protect_from_cancel(() => app.stop_lifecycles())

    let resp = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/mid-cancel"),
    )
    assert_eq(resp.status, 200)
    match resp.body {
      @http.Body::Stream(stream) =>
        @async.with_task_group(g => {
          // Task A suspends inside next_chunk() awaiting /api/slow (80ms)
          ignore(
            g.spawn(allow_failure=true, () => {
              let _ = (stream.next_chunk)()
            }),
          )
          // Task B cancels the stream at 20ms WHILE Task A holds read_promise on stack
          ignore(
            g.spawn(() => {
              @async.sleep(20)
              (stream.cancel)("concurrent mid-await cancel")
            }),
          )
        })
      _ => abort("expected Body::Stream")
    }
    @async.sleep(30)
    assert_eq(engine.pool_stats().in_use, 0)

    // Subsequent healthy request succeeds on clean rebuilt worker
    let r2 = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/mid-cancel"),
    )
    assert_eq(r2.status, 200)
    match r2.body {
      @http.Body::Stream(s2) => {
        let c = (s2.next_chunk)()
        assert_true(c is Some(_))
        (s2.cancel)("done")
      }
      _ => abort("expected Body::Stream")
    }
    @async.sleep(30)
    assert_eq(engine.pool_stats().in_use, 0)
  })
}

///|
async test "REQ-SSR-06 / P0-2 & P0-3: sealed host bridge, 0ms setTimeout non-starvation, and outer wall timeout" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/check-sealed") {
    #|      return Response.json({
    #|        hostHidden: globalThis.__ciallo_host === undefined,
    #|        runtimeHidden: globalThis.__ciallo_runtime === undefined,
    #|      });
    #|    }
    #|    if (url.pathname === "/spin0") {
    #|      function spin() { setTimeout(spin, 0); }
    #|      spin();
    #|      return new Promise(() => {});
    #|    }
    #|    if (url.pathname === "/wall") {
    #|      await fetch("http://ciallo.internal/api/hang");
    #|      return new Response("late");
    #|    }
    #|    return new Response("fast-ok");
    #|  }
    #|};

  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=2,
      min_idle=1,
      max_cpu_slice_ms=150,
      max_render_wall_ms=300,
    ),
  )
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/hang", _ctx => {
      @async.sleep(600)
      @http.Response::text("too-late")
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. __ciallo_host and __ciallo_runtime are deleted from globalThis
  let r_sealed = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/check-sealed"),
  )
  assert_eq(r_sealed.status, 200)
  assert_eq(
    @json.parse(r_sealed.body.read_all_text()),
    Json::object({
      "hostHidden": Json::boolean(true),
      "runtimeHidden": Json::boolean(true),
    }),
  )

  // 2. setTimeout(spin, 0) yields cooperatively so concurrent /fast finishes immediately and spin0 aborts with 504
  let fast_status : Ref[Int32] = { val: 0, }
  let spin_status : Ref[Int32] = { val: 0, }
  @async.with_task_group(g => {
    ignore(
      g.spawn(() => {
        let r = app.fetch(
          @http.Request::Request(meth=@http.Method::Get, url="/spin0"),
        )
        spin_status.val = r.status
      }),
    )
    ignore(
      g.spawn(() => {
        @async.sleep(5)
        let r = app.fetch(
          @http.Request::Request(meth=@http.Method::Get, url="/fast"),
        )
        fast_status.val = r.status
      }),
    )
  })
  assert_eq(fast_status.val, 200)
  assert_eq(spin_status.val, 504)
  assert_eq(engine.pool_stats().in_use, 0)

  // 3. Outer wall-clock timeout (300ms) aborts hanging fetch (600ms) with 504
  let r_wall = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/wall"),
  )
  assert_eq(r_wall.status, 504)
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "REQ-SSR-06 / P1-1..P1-5: parallel ALS branches, embedded ALS, this binding, POST, URL/SSRF, crypto.subtle, HEAD stream, options clamping" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  brand: "ciallo-bound-this",
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/als-parallel") {
    #|      const pA = als.run({ id: "A" }, async () => {
    #|        const r = await fetch("http://ciallo.internal/api/tag?v=A");
    #|        const j = await r.json();
    #|        return als.getStore().id + ":" + j.v;
    #|      });
    #|      const leakedOutside = als.getStore() !== undefined;
    #|      const pB = als.run({ id: "B" }, async () => {
    #|        const r = await fetch("http://ciallo.internal/api/tag?v=B");
    #|        const j = await r.json();
    #|        return als.getStore().id + ":" + j.v;
    #|      });
    #|      const [a, b] = await Promise.all([pA, pB]);
    #|      return Response.json({ a, b, leakedOutside, thisBrand: this.brand });
    #|    }
    #|    if (url.pathname === "/url-and-ssrf") {
    #|      const rel = new URL("/redirect?next=https://evil.com", req.url);
    #|      const blocked = [];
    #|      for (const bad of ["http://ciallo.internal:8080/x", "//evil.com/x", "/\\evil.com/x", "ftp://evil.com/x"]) {
    #|        try {
    #|          await fetch(bad);
    #|          blocked.push("ALLOWED:" + bad);
    #|        } catch (_) {
    #|          blocked.push("BLOCKED");
    #|        }
    #|      }
    #|      return Response.json({ relHref: rel.href, relOrigin: rel.origin, blocked });
    #|    }
    #|    if (url.pathname === "/post-echo") {
    #|      const data = await req.json();
    #|      return Response.json({ echoed: data, method: req.method });
    #|    }
    #|    if (url.pathname === "/crypto-strict") {
    #|      let rejectedSha512 = false;
    #|      try {
    #|        await crypto.subtle.importKey("raw", new Uint8Array([1, 2, 3]), { name: "HMAC", hash: "SHA-512" }, false, ["sign"]);
    #|      } catch (_) {
    #|        rejectedSha512 = true;
    #|      }
    #|      const verifyOnly = await crypto.subtle.importKey("raw", new Uint8Array([1, 2, 3]), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
    #|      let rejectedSign = false;
    #|      try {
    #|        await crypto.subtle.sign("HMAC", verifyOnly, new Uint8Array([4, 5]));
    #|      } catch (_) {
    #|        rejectedSign = true;
    #|      }
    #|      const signOnly = await crypto.subtle.importKey("raw", new Uint8Array([1, 2, 3]), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    #|      const sig = await crypto.subtle.sign("HMAC", signOnly, new Uint8Array([4, 5]));
    #|      const verifyOk = await crypto.subtle.verify("HMAC", verifyOnly, sig, new Uint8Array([4, 5]));
    #|      let rejectedFloat = false;
    #|      try {
    #|        crypto.getRandomValues(new Float32Array(2));
    #|      } catch (_) {
    #|        rejectedFloat = true;
    #|      }
    #|      const unpaddedAtob = atob("Y2lhbGxv");
    #|      return Response.json({ rejectedSha512, rejectedSign, verifyOk, rejectedFloat, unpaddedAtob });
    #|    }
    #|    if (url.pathname === "/head-stream") {
    #|      const s = new ReadableStream({
    #|        start(c) { c.enqueue("body-chunk"); c.close(); }
    #|      });
    #|      return new Response(s, { status: 200 });
    #|    }
    #|    return new Response("ok");
    #|  }
    #|};

  // Compile to embedded bytecode (also verifies `node:async_hooks` in from_embedded!)
  let bundle = @ssr_qjs.compile_esm_bundle(
    entry_specifier="entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
  )
  let mock_ext = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text("ext")
  })
  // Constructor clamping verification
  let clamped = @ssr_qjs.QjsPoolOptions::QjsPoolOptions(
    pool_size=-2,
    min_idle=-5,
    acquire_timeout_ms=0,
    max_cpu_slice_ms=-1,
    max_render_wall_ms=0,
    max_memory_bytes=-1L,
    max_stack_bytes=-1L,
  )
  assert_eq(clamped.pool_size, 1)
  assert_eq(clamped.min_idle, 0)
  assert_eq(clamped.acquire_timeout_ms, 1)
  assert_eq(clamped.max_cpu_slice_ms, 1)
  assert_eq(clamped.max_render_wall_ms, 1)
  assert_eq(clamped.max_memory_bytes, 1_048_576L)
  assert_eq(clamped.max_stack_bytes, 262_144L)

  // Struct-literal with negative pool/memory/stack values must be safely clamped by build_qjs_engine
  let unclamped : @ssr_qjs.QjsPoolOptions = {
    pool_size: -2,
    min_idle: -5,
    acquire_timeout_ms: 2000,
    max_cpu_slice_ms: 500,
    max_render_wall_ms: 2000,
    max_memory_bytes: -1L,
    max_stack_bytes: -1L,
    allow_external_fetch: false,
    gc_interval_requests: -10,
    max_requests_per_worker: -10,
  }
  let _ = mock_ext
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(bundle~, options=unclamped)
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/tag", ctx => {
      let v = ctx.request().url.query_first("v").unwrap_or("")
      @async.sleep(5)
      @http.Response::json({ "v": v })
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. Parallel ALS branches (Promise.all) + zero sync leak + `this` binding
  let r_als = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/als-parallel"),
  )
  assert_eq(r_als.status, 200)
  assert_eq(
    @json.parse(r_als.body.read_all_text()),
    Json::object({
      "a": Json::string("A:A"),
      "b": Json::string("B:B"),
      "leakedOutside": Json::boolean(false),
      "thisBrand": Json::string("ciallo-bound-this"),
    }),
  )

  // 2. Relative URL with `://` in query & SSRF matrix blocked
  let r_url = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/url-and-ssrf"),
  )
  assert_eq(r_url.status, 200)
  assert_eq(
    @json.parse(r_url.body.read_all_text()),
    Json::object({
      "relHref": Json::string(
        "http://ciallo.internal/redirect?next=https://evil.com",
      ),
      "relOrigin": Json::string("http://ciallo.internal"),
      "blocked": Json::array([
        Json::string("BLOCKED"),
        Json::string("BLOCKED"),
        Json::string("BLOCKED"),
        Json::string("BLOCKED"),
      ]),
    }),
  )

  // 3. POST request body forwarding
  let r_post = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/post-echo",
      body=@http.Body::Text("{\"hello\":123}"),
    ),
  )
  assert_eq(r_post.status, 200)
  assert_eq(
    @json.parse(r_post.body.read_all_text()),
    Json::object({
      "echoed": Json::object({ "hello": Json::number(123.0) }),
      "method": Json::string("POST"),
    }),
  )

  // 4. crypto.subtle strict algorithm/usage checks & unpadded atob
  let r_crypto = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/crypto-strict"),
  )
  assert_eq(r_crypto.status, 200)
  assert_eq(
    @json.parse(r_crypto.body.read_all_text()),
    Json::object({
      "rejectedSha512": Json::boolean(true),
      "rejectedSign": Json::boolean(true),
      "verifyOk": Json::boolean(true),
      "rejectedFloat": Json::boolean(true),
      "unpaddedAtob": Json::string("ciallo"),
    }),
  )

  // 5. HEAD request stripping a ReadableStream response cleanly cancels and releases lease
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let r_head = app.fetch(
    @http.Request::Request(meth=@http.Method::Head, url="/head-stream"),
    exec_ctx~,
  )
  assert_eq(r_head.status, 200)
  exec_ctx.drain_background()
  assert_eq(engine.pool_stats().in_use, 0)

  // 6. compile_esm_bundle error paths (missing entry, JS syntax error)
  let missing_err = try {
    let _ = @ssr_qjs.compile_esm_bundle(
      entry_specifier="/nope.mjs",
      modules=Map([("/entry.mjs", "export default {}")]),
    )
    false
  } catch {
    @ssr.SsrError::EngineUnavailable(_) => true
    _ => false
  }
  assert_true(missing_err)

  let syntax_err = try {
    let _ = @ssr_qjs.compile_esm_bundle(
      entry_specifier="/bad.mjs",
      modules=Map([("/bad.mjs", "export default { invalid {{{")]),
    )
    false
  } catch {
    @ssr.SsrError::ScriptException(_) => true
    _ => false
  }
  assert_true(syntax_err)
}

///|
async test "TASK-7.3: WinterTC real-framework hardening (MessageChannel, BYOB/pullAgain/tee ReadableStream, encodeInto/stream TextDecoder, ALS snapshot/bind/exit, AbortSignal.any/timeout, process.env)" {
  let helper_js =
    #|export const helperTag = "dynamic-import-ok";
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|
    #|    if (url.pathname === "/als-framework") {
    #|      const hasGlobalAls = globalThis.AsyncLocalStorage === AsyncLocalStorage;
    #|      let snapFn = null;
    #|      let boundFn = null;
    #|      const out = await als.run({ reqId: "nuxt-vinext-42" }, async () => {
    #|        await Promise.resolve();
    #|        const afterMicrotask = als.getStore()?.reqId;
    #|        const mod = await import("./helper.mjs");
    #|        const afterDynImport = als.getStore()?.reqId + ":" + mod.helperTag;
    #|        const exited = als.exit(() => als.getStore() === undefined);
    #|        snapFn = AsyncLocalStorage.snapshot();
    #|        boundFn = AsyncLocalStorage.bind(function (suffix) {
    #|          return (als.getStore()?.reqId ?? "none") + suffix;
    #|        });
    #|        return { afterMicrotask, afterDynImport, exited };
    #|      });
    #|      const outsideIsEmpty = als.getStore() === undefined;
    #|      const fromSnapshot = snapFn(() => als.getStore()?.reqId);
    #|      const fromBind = boundFn(":bound");
    #|      return Response.json({
    #|        hasGlobalAls,
    #|        ...out,
    #|        outsideIsEmpty,
    #|        fromSnapshot,
    #|        fromBind,
    #|      });
    #|    }
    #|
    #|    if (url.pathname === "/message-channel-and-shell") {
    #|      // Verifies MessageChannel preserves ALS and 0ms macrotasks flush shell before slow fetch()
    #|      const encoder = new TextEncoder();
    #|      let slowFetchPromise = null;
    #|      const stream = new ReadableStream({
    #|        start(controller) {
    #|          als.run({ ch: "mc-ok" }, () => {
    #|            slowFetchPromise = fetch("http://ciallo.internal/api/slow");
    #|            const mc = new MessageChannel();
    #|            mc.port1.onmessage = async (evt) => {
    #|              const tag = als.getStore()?.ch ?? "lost";
    #|              controller.enqueue(encoder.encode(`SHELL:${evt.data}:${tag}|`));
    #|              const resp = await slowFetchPromise;
    #|              const body = await resp.text();
    #|              controller.enqueue(encoder.encode(`RESOLVED:${body}`));
    #|              controller.close();
    #|            };
    #|            mc.port2.postMessage("flush");
    #|          });
    #|        },
    #|      });
    #|      return new Response(stream, {
    #|        status: 200,
    #|        headers: { "content-type": "text/plain; charset=utf-8" },
    #|      });
    #|    }
    #|
    #|    if (url.pathname === "/streams-and-codecs") {
    #|      // 1. WHATWG pullAgain: highWaterMark=0 + async pull while second reader.read() is queued
    #|      const items = ["c1", "c2", "c3"];
    #|      let idx = 0;
    #|      const pullAgainStream = new ReadableStream(
    #|        {
    #|          async pull(controller) {
    #|            if (idx >= items.length) {
    #|              controller.close();
    #|              return;
    #|            }
    #|            controller.enqueue(new TextEncoder().encode(items[idx++]));
    #|            await Promise.resolve();
    #|          },
    #|        },
    #|        { highWaterMark: 0 },
    #|      );
    #|      const paReader = pullAgainStream.getReader();
    #|      const p1 = paReader.read();
    #|      const p2 = paReader.read();
    #|      const p3 = paReader.read();
    #|      const p4 = paReader.read();
    #|      const [r1, r2, r3, r4] = await Promise.all([p1, p2, p3, p4]);
    #|      const dec = new TextDecoder();
    #|      const pullAgainText = [r1, r2, r3].map((r) => dec.decode(r.value)).join(",") + ":" + r4.done;
    #|
    #|      // 2. BYOB byte stream
    #|      const byteStream = new ReadableStream({
    #|        type: "bytes",
    #|        pull(controller) {
    #|          const req = controller.byobRequest;
    #|          if (req) {
    #|            const view = new Uint8Array(req.view.buffer, req.view.byteOffset, req.view.byteLength);
    #|            view.set([65, 66, 67]);
    #|            req.respond(3);
    #|            controller.close();
    #|          }
    #|        },
    #|      });
    #|      const byobReader = byteStream.getReader({ mode: "byob" });
    #|      const byobChunk = await byobReader.read(new Uint8Array(8));
    #|      const byobDone = await byobReader.read(new Uint8Array(8));
    #|      const byobText = new TextDecoder().decode(byobChunk.value) + ":" + byobDone.done;
    #|
    #|      // 3. Response.prototype.clone() on streaming response (via ReadableStream.tee)
    #|      const teeSrc = new ReadableStream({
    #|        start(c) {
    #|          c.enqueue(new TextEncoder().encode("hello-"));
    #|          c.enqueue(new TextEncoder().encode("clone"));
    #|          c.close();
    #|        },
    #|      });
    #|      const origResp = new Response(teeSrc, { status: 201, headers: { "x-clone": "yes" } });
    #|      const clonedResp = origResp.clone();
    #|      const [origText, clonedText] = await Promise.all([origResp.text(), clonedResp.text()]);
    #|
    #|      // 4. TextEncoder.encodeInto exact codepoint boundary + TextDecoder streaming
    #|      const enc = new TextEncoder();
    #|      const dst = new Uint8Array(5); // "a" (1B) + "中" (3B) = 4B; emoji "😀" (4B) won't fit!
    #|      const ei = enc.encodeInto("a中😀", dst);
    #|      const fullEmoji = enc.encode("中😀"); // 3 + 4 = 7 bytes
    #|      const streamDec = new TextDecoder();
    #|      const part1 = streamDec.decode(fullEmoji.subarray(0, 2), { stream: true });
    #|      const part2 = streamDec.decode(fullEmoji.subarray(2, 5), { stream: true });
    #|      const part3 = streamDec.decode(fullEmoji.subarray(5), { stream: false });
    #|
    #|      // 5. AbortSignal.any / AbortSignal.timeout / process.env / Headers iterable / URL.canParse / Blob / DOMException
    #|      const ac1 = new AbortController();
    #|      const ac2 = new AbortController();
    #|      const combined = AbortSignal.any([ac1.signal, ac2.signal]);
    #|      ac2.abort("stop-2");
    #|      const timeoutSig = AbortSignal.timeout(10);
    #|      await new Promise((resolve) => {
    #|        timeoutSig.addEventListener("abort", resolve, { once: true });
    #|      });
    #|      const mapHeaders = new Headers(new Map([["X-One", "1"], ["X-Two", "2"]]));
    #|      const blobText = await new Blob(["ciallo-", "blob"], { type: "text/plain" }).text();
    #|      const nextTickVal = await new Promise((resolve) => {
    #|        als.run({ nt: "nt-ok" }, () => {
    #|          process.nextTick(() => resolve(als.getStore()?.nt ?? "lost"));
    #|        });
    #|      });
    #|
    #|      return Response.json({
    #|        pullAgainText,
    #|        byobText,
    #|        origText,
    #|        clonedText,
    #|        encodeIntoRead: ei.read,
    #|        encodeIntoWritten: ei.written,
    #|        streamDecoded: part1 + part2 + part3,
    #|        anyAborted: combined.aborted && combined.reason === "stop-2",
    #|        timeoutAborted: timeoutSig.aborted && timeoutSig.reason instanceof DOMException && timeoutSig.reason.name === "TimeoutError",
    #|        processFrozen: Object.isFrozen(process.env) && process.env.NODE_ENV === "production",
    #|        nextTickVal,
    #|        headersFromMap: mapHeaders.get("x-one") + ":" + mapHeaders.get("x-two"),
    #|        urlCanParseOk: URL.canParse("https://ciallo.dev/a") && !URL.canParse("not a url"),
    #|        blobText,
    #|      });
    #|    }
    #|
    #|    return new Response("ok");
    #|  },
    #|};
  let bundle = @ssr_qjs.compile_esm_bundle(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js), ("/helper.mjs", helper_js)]),
  )
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle~,
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=1),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/slow", _ctx => {
      @async.sleep(25)
      @http.Response::text("SLOW_DATA")
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. ALS framework semantics (globalThis.AsyncLocalStorage, snapshot, bind, dynamic import, exit)
  let r_als = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/als-framework"),
  )
  assert_eq(r_als.status, 200)
  assert_eq(
    @json.parse(r_als.body.read_all_text()),
    Json::object({
      "hasGlobalAls": Json::boolean(true),
      "afterMicrotask": Json::string("nuxt-vinext-42"),
      "afterDynImport": Json::string("nuxt-vinext-42:dynamic-import-ok"),
      "exited": Json::boolean(true),
      "outsideIsEmpty": Json::boolean(true),
      "fromSnapshot": Json::string("nuxt-vinext-42"),
      "fromBind": Json::string("nuxt-vinext-42:bound"),
    }),
  )

  // 2. MessageChannel + 0ms macrotask flushes streaming shell chunk BEFORE slow fetch resolves
  let r_mc = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/message-channel-and-shell",
    ),
  )
  assert_eq(r_mc.status, 200)
  match r_mc.body {
    @http.Body::Stream(stream) => {
      let c1 = match (stream.next_chunk)() {
        Some(b) => @utf8.decode_lossy(b)
        None => fail("expected first shell chunk from MessageChannel")
      }
      assert_eq(c1, "SHELL:flush:mc-ok|")
      let c2 = match (stream.next_chunk)() {
        Some(b) => @utf8.decode_lossy(b)
        None => fail("expected second resolved chunk after slow fetch")
      }
      assert_eq(c2, "RESOLVED:SLOW_DATA")
      assert_true((stream.next_chunk)() is None)
    }
    _ => fail("expected streaming Body::Stream")
  }

  // 3. Streams (pullAgain, BYOB, Response.clone), encodeInto, streaming TextDecoder, AbortSignal, process, Headers, URL, Blob
  let r_sc = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/streams-and-codecs"),
  )
  assert_eq(r_sc.status, 200)
  assert_eq(
    @json.parse(r_sc.body.read_all_text()),
    Json::object({
      "pullAgainText": Json::string("c1,c2,c3:true"),
      "byobText": Json::string("ABC:true"),
      "origText": Json::string("hello-clone"),
      "clonedText": Json::string("hello-clone"),
      "encodeIntoRead": Json::number(2.0),
      "encodeIntoWritten": Json::number(4.0),
      "streamDecoded": Json::string("中😀"),
      "anyAborted": Json::boolean(true),
      "timeoutAborted": Json::boolean(true),
      "processFrozen": Json::boolean(true),
      "nextTickVal": Json::string("nt-ok"),
      "headersFromMap": Json::string("1:2"),
      "urlCanParseOk": Json::boolean(true),
      "blobText": Json::string("ciallo-blob"),
    }),
  )
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "SSR-02: CPU slice timeout caught by JS try/catch still taints and evicts dirty QjsWorker" {
  let entry_js =
    #|let poisoned = false;
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/spin-caught") {
    #|      poisoned = true;
    #|      try {
    #|        while (true) {}
    #|      } catch (_err) {
    #|        return new Response("caught-fallback");
    #|      }
    #|    }
    #|    return new Response(poisoned ? "DIRTY" : "CLEAN");
    #|  }
    #|};
  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=1,
      min_idle=0,
      max_cpu_slice_ms=25,
      max_render_wall_ms=500,
    ),
  )
  defer @async.protect_from_cancel(() => engine.on_stop())
  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // Request 1 mutates module global `poisoned = true`, hits CPU interrupt, catches it in JS
  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/spin-caught"),
  )
  assert_true(r1.status == 200 || r1.status == 504)

  // Request 2 MUST run on a fresh rebuilt worker (`CLEAN`), NEVER seeing `poisoned = true` (`DIRTY`)!
  let r2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/check"),
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.body.read_all_text(), "CLEAN")
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "QjsSsrEngine runs periodic GC, rotates workers after max_requests_per_worker, and detaches AbortSignal.any listeners" {
  let entry_js =
    #|let workerCounter = 0;
    #|const longLived = new AbortController();
    #|export default {
    #|  async fetch() {
    #|    workerCounter += 1;
    #|    // Exercise MessageChannel cyclic cleanup and AbortSignal.any listener detachment
    #|    const ch = new MessageChannel();
    #|    ch.port1.close();
    #|    ch.port2.close();
    #|    const reqAc = new AbortController();
    #|    const combined = AbortSignal.any([longLived.signal, reqAc.signal]);
    #|    reqAc.abort("done");
    #|    const remainingListeners = (longLived.signal._etListeners.get("abort") || []).length;
    #|    return new Response(JSON.stringify({
    #|      count: workerCounter,
    #|      aborted: combined.aborted,
    #|      remainingListeners,
    #|    }), { headers: { "content-type": "application/json" } });
    #|  }
    #|};
  let engine = @ssr_qjs.QjsSsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=1,
      min_idle=0,
      gc_interval_requests=2,
      max_requests_per_worker=3,
    ),
  )
  defer @async.protect_from_cancel(() => engine.on_stop())
  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  let counts : Array[Int32] = []
  for _ in 0..<5 {
    let resp = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/"),
    )
    assert_eq(resp.status, 200)
    let parsed = @json.parse(resp.body.read_all_text())
    match parsed {
      Object(m) => {
        match m.get("count") {
          Some(Number(n, ..)) => counts.push(n.to_int())
          _ => fail("missing count")
        }
        assert_eq(m.get("aborted"), Some(Json::boolean(true)))
        assert_eq(m.get("remainingListeners"), Some(Json::number(0.0)))
      }
      _ => fail("expected JSON object")
    }
  }
  // Worker serves requests 1, 2 (GC runs), 3 (rotated out), then fresh worker serves 1, 2!
  assert_eq(counts, [1, 2, 3, 1, 2])
  assert_eq(engine.pool_stats().in_use, 0)
}
