///|
async test "CIALLO-V8-06: ESM modules, WinterTC APIs, cookies, POST body, this-binding, Snapshot & Code Cache" {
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
    #|  prefix: "v8-this",
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (req.method === "POST") {
    #|      const body = await req.json();
    #|      return Response.json({ prefix: this.prefix, echo: body.msg });
    #|    }
    #|    if (url.pathname === "/redirect") {
    #|      return Response.redirect("/target", 302);
    #|    }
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
    #|    const headers = new Headers({
    #|      "content-type": "text/html; charset=utf-8",
    #|      "x-verified": String(verified),
    #|      "x-b64": b64,
    #|      "x-uuid-len": String(uuid.length),
    #|      "x-this": this.prefix,
    #|    });
    #|    headers.append("set-cookie", "a=1; Path=/; HttpOnly");
    #|    headers.append("set-cookie", "b=2; Path=/");
    #|    return new Response(`<html>${formatBadge(decoded, toHex(digest))}</html>`, { status: 200, headers });
    #|  }
    #|};

  let modules : Map[String, String] = Map([
    ("/entry.mjs", entry_js),
    ("/helper.mjs", helper_js),
  ])

  // 1. Source ESM mode with Snapshot + Module Code Cache enabled (default)
  let src_engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules~,
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=2,
      min_idle=1,
      enable_snapshot=true,
      enable_code_cache=true,
    ),
  )
  assert_eq(src_engine.engine_name(), "v8")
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
  assert_eq(resp.headers.get("x-this"), Some("v8-this"))
  assert_eq(resp.cookies.length(), 2)
  assert_eq(resp.cookies[0].name, "a")
  assert_eq(resp.cookies[1].name, "b")
  let html = resp.body.read_all_text()
  assert_true(html.contains("Ciallo</span></html>"))

  // POST JSON body & preserved `this`
  let post_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/submit",
      body=@http.Body::Text("{\"msg\":\"hi-v8\"}"),
    ),
  )
  assert_eq(post_resp.status, 200)
  assert_eq(
    @json.parse(post_resp.body.read_all_text()),
    Json::object({
      "prefix": Json::string("v8-this"),
      "echo": Json::string("hi-v8"),
    }),
  )

  // Redirect
  let redir = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/redirect"),
  )
  assert_eq(redir.status, 302)
  assert_eq(redir.headers.get("location"), Some("/target"))

  assert_eq(src_engine.pool_stats().in_use, 0)
  assert_eq(src_engine.check().ok, true)
  src_engine.on_stop()
  assert_eq(src_engine.pool_stats().closed, true)
  assert_eq(src_engine.check().ok, false)

  // 2. Embedded UTF-8 sources mode with Snapshot disabled (fallback eval_js bootstrap)
  let emb_engine = @ssr_v8.V8SsrEngine::from_embedded_sources(
    entry_specifier="/entry.mjs",
    modules=[
      ("/entry.mjs", @utf8.encode(entry_js)),
      ("/helper.mjs", @utf8.encode(helper_js)),
    ],
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=2,
      min_idle=1,
      enable_snapshot=false,
      enable_code_cache=false,
    ),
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
async test "CIALLO-V8-06: Promise.all concurrent loopback_fetch fan-out and external fetch gate" {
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

  let engine_locked = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=2,
      min_idle=0,
      allow_external_fetch=false,
    ),
  )
  defer @async.protect_from_cancel(() => engine_locked.on_stop())

  let app = @core.App::App()
    .get("/api/a", ctx => {
      @async.sleep(20)
      @http.Response::json({
        "from": "a",
        "auth": ctx.request().header("authorization").unwrap_or("none"),
      })
    })
    .get("/api/b", ctx => {
      @async.sleep(20)
      @http.Response::json({
        "from": "b",
        "cookie": ctx.request().header("cookie").unwrap_or("none"),
      })
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine=engine_locked))

  let h = @http.Headers::Headers()
  h.set("authorization", "Bearer tok-v8")
  h.set("cookie", "sid=v8xyz")
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/combo", headers=h),
  )
  assert_eq(resp.status, 200)
  assert_eq(
    @json.parse(resp.body.read_all_text()),
    Json::object({
      "a": Json::object({
        "from": Json::string("a"),
        "auth": Json::string("Bearer tok-v8"),
      }),
      "b": Json::object({
        "from": Json::string("b"),
        "cookie": Json::string("sid=v8xyz"),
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
    @http.Response::text("ext-v8-payload", status=200)
  })
  let engine_ext = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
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
  assert_true(r_ext.body.read_all_text().contains("ext-v8-payload"))
}

///|
async test "CIALLO-V8-06: 20 concurrent requests & Promise.all branches with AsyncLocalStorage have zero leakage" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const reqId = req.headers.get("x-req-id") || "missing";
    #|    const [b1, b2] = await Promise.all([
    #|      als.run({ tag: reqId + ":A" }, async () => {
    #|        const before = als.getStore().tag;
    #|        const r = await fetch(`http://ciallo.internal/api/echo?id=${encodeURIComponent(reqId + ":A")}`);
    #|        const data = await r.json();
    #|        const after = als.getStore().tag;
    #|        return { before, echoed: data.id, after };
    #|      }),
    #|      als.run({ tag: reqId + ":B" }, async () => {
    #|        const before = als.getStore().tag;
    #|        const r = await fetch(`http://ciallo.internal/api/echo?id=${encodeURIComponent(reqId + ":B")}`);
    #|        const data = await r.json();
    #|        const after = als.getStore().tag;
    #|        return { before, echoed: data.id, after };
    #|      }),
    #|    ]);
    #|    return Response.json({ b1, b2 });
    #|  }
    #|};

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(pool_size=4, min_idle=2),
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
          results[idx] = (resp.status, resp.body.read_all_text())
        }),
      )
    }
  })

  for i in 0..<20 {
    let (status, body) = results[i]
    assert_eq(status, 200)
    let a = "req-\{i}:A"
    let b = "req-\{i}:B"
    assert_eq(
      @json.parse(body),
      Json::object({
        "b1": Json::object({
          "before": Json::string(a),
          "echoed": Json::string(a),
          "after": Json::string(a),
        }),
        "b2": Json::object({
          "before": Json::string(b),
          "echoed": Json::string(b),
          "after": Json::string(b),
        }),
      }),
    )
  }
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "CIALLO-V8-06: Streaming SSR with 20 concurrent requests, mid-stream cancel & TransformStream leaks zero leases" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/transform") {
    #|      const src = new ReadableStream({
    #|        start(controller) {
    #|          controller.enqueue("hello ");
    #|          controller.enqueue("v8");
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
    #|    if (url.pathname === "/mid-cancel") {
    #|      const stream = new ReadableStream({
    #|        async pull(controller) {
    #|          const r = await fetch("http://ciallo.internal/api/slow");
    #|          if (!req.signal.aborted) {
    #|            controller.enqueue(await r.text());
    #|          }
    #|        }
    #|      });
    #|      return new Response(stream);
    #|    }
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

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=4,
      min_idle=1,
      acquire_timeout_ms=4000,
    ),
  )

  let app = @core.App::App()
    .get("/api/slow", _ctx => {
      @async.sleep(80)
      @http.Response::text("slow-chunk")
    })
    .use_bundle(engine.ssr_bundle())

  @async.with_task_group(bg => {
    app.start_lifecycles(group=bg)
    defer @async.protect_from_cancel(() => app.stop_lifecycles())

    // 1. TransformStream pipeThrough
    let r_tx = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/transform"),
    )
    assert_eq(r_tx.status, 200)
    assert_eq(r_tx.body.read_all_text(), "HELLO V8!")

    // 2. 20 concurrent streams with half mid-stream cancelled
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
                  let sb = StringBuilder()
                  while (stream.next_chunk)() is Some(chunk) {
                    sb.write_string(@utf8.decode_lossy(chunk))
                  }
                  full_bodies[idx] = sb.to_string()
                } else {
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

    // 3. Concurrent stream.cancel() while next_chunk() is suspended awaiting slow I/O
    let r_mid = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/mid-cancel"),
    )
    assert_eq(r_mid.status, 200)
    match r_mid.body {
      @http.Body::Stream(stream) =>
        @async.with_task_group(g => {
          ignore(
            g.spawn(allow_failure=true, () => {
              let _ = (stream.next_chunk)()
            }),
          )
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
  })
}

///|
async test "CIALLO-V8-06: sandbox self-heals from infinite loop, OOM, 508 recursion, uncaught errors, sealed bridge & timers" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/check-sealed") {
    #|      return Response.json({
    #|        hostHidden: globalThis.__ciallo_host === undefined,
    #|        initHidden: globalThis.__ciallo_init_host === undefined,
    #|        runtimeHidden: globalThis.__ciallo_runtime === undefined,
    #|      });
    #|    }
    #|    if (url.pathname === "/loop") {
    #|      while (true) {}
    #|    }
    #|    if (url.pathname === "/oom-ab") {
    #|      const big = new Uint8Array(128 * 1024 * 1024);
    #|      return new Response(String(big.byteLength));
    #|    }
    #|    if (url.pathname === "/oom-heap") {
    #|      const chunks = [];
    #|      while (true) {
    #|        chunks.push(new Array(65536).fill("x"));
    #|      }
    #|    }
    #|    if (url.pathname === "/self") {
    #|      const r = await fetch("http://ciallo.internal/self");
    #|      return new Response(await r.text(), {
    #|        status: r.status,
    #|        headers: { "content-type": r.headers.get("content-type") || "application/problem+json; charset=utf-8" }
    #|      });
    #|    }
    #|    if (url.pathname === "/throw") {
    #|      throw new Error("boom-from-v8");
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
    #|    return new Response("v8-healthy-ok", { status: 200 });
    #|  }
    #|};

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=6,
      min_idle=1,
      max_cpu_slice_ms=120,
      max_render_wall_ms=800,
      max_heap_mb=24,
      gc_interval_requests=2,
    ),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/hang", _ctx => {
      @async.sleep(1200)
      @http.Response::text("too-late")
    })
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine~,
        options=@ssr.SsrOptions::SsrOptions(max_loopback_depth=4),
      ),
    )

  // 1. Sealed host bridge
  let r_sealed = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/check-sealed"),
  )
  assert_eq(r_sealed.status, 200)
  assert_eq(
    @json.parse(r_sealed.body.read_all_text()),
    Json::object({
      "hostHidden": Json::boolean(true),
      "initHidden": Json::boolean(true),
      "runtimeHidden": Json::boolean(true),
    }),
  )

  // 2. Infinite loop aborted by V8 watchdog -> 504, then recovers
  let r_loop = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/loop"),
  )
  assert_eq(r_loop.status, 504)
  assert_eq(engine.pool_stats().in_use, 0)

  let r_ok1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_ok1.status, 200)
  assert_eq(r_ok1.body.read_all_text(), "v8-healthy-ok")

  // 3. ArrayBuffer / Uint8Array OOM (128 MiB under 24 MiB limit) -> 503, then recovers
  let r_oom_ab = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/oom-ab"),
  )
  assert_eq(r_oom_ab.status, 503)
  assert_eq(engine.pool_stats().in_use, 0)

  // 4. JS Heap OOM under 24 MiB limit -> 503 (or 504 if watchdog fires first), process survives & recovers
  let r_oom_heap = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/oom-heap"),
  )
  assert_true(r_oom_heap.status == 503 || r_oom_heap.status == 504)
  assert_eq(engine.pool_stats().in_use, 0)

  let r_ok2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_ok2.status, 200)
  assert_eq(r_ok2.body.read_all_text(), "v8-healthy-ok")

  // 5. Self-recursion -> 508 Loop Detected at depth 4
  let r_self = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/self"),
  )
  assert_eq(r_self.status, 508)
  assert_true(r_self.body.read_all_text().contains("LOOPBACK_DEPTH_EXCEEDED"))
  assert_eq(engine.pool_stats().in_use, 0)

  // 6. Uncaught JS error -> 500 redacted in debug=false, worker stays healthy
  let r_throw = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/throw"),
  )
  assert_eq(r_throw.status, 500)
  assert_false(r_throw.body.read_all_text().contains("boom-from-v8"))
  assert_eq(engine.pool_stats().in_use, 0)

  // 7. 0ms setTimeout spin does not starve concurrent request & aborts with 504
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
        @async.sleep(10)
        let r = app.fetch(
          @http.Request::Request(meth=@http.Method::Get, url="/ok"),
        )
        fast_status.val = r.status
      }),
    )
  })
  assert_eq(fast_status.val, 200)
  assert_eq(spin_status.val, 504)

  // 8. Outer wall timeout cancels slow I/O
  let r_wall = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/wall"),
  )
  assert_eq(r_wall.status, 504)
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "CIALLO-V8-06: V8-unique capabilities — embedded ICU Intl, WebAssembly, native .ts with 1:1 line numbers, and static+dynamic ESM singleton" {
  let shared_ts =
    #|export interface CounterState {
    #|  count: number;
    #|}
    #|export const sharedState: CounterState = { count: 0 };
    #|export function bump(): number {
    #|  sharedState.count += 1;
    #|  return sharedState.count;
    #|}
  let lazy_ts =
    #|import { sharedState, bump } from "./shared.ts";
    #|export function readAndBump(): { before: number; after: number } {
    #|  const before: number = sharedState.count;
    #|  const after: number = bump();
    #|  return { before, after };
    #|}
  let entry_ts =
    #|import { sharedState, bump } from "./shared.ts";
    #|
    #|interface RenderPayload {
    #|  formattedNum: string;
    #|  formattedDate: string;
    #|  wasmSum: number;
    #|  staticBefore: number;
    #|  dynamicBefore: number;
    #|  dynamicAfter: number;
    #|  sameSingleton: boolean;
    #|}
    #|
    #|// Minimal valid WebAssembly module: (func (export "add") (param i32 i32) (result i32) (i32.add (local.get 0) (local.get 1)))
    #|const ADD_WASM = new Uint8Array([
    #|  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    #|  0x01, 0x07, 0x01, 0x60, 0x02, 0x7f, 0x7f, 0x01, 0x7f,
    #|  0x03, 0x02, 0x01, 0x00,
    #|  0x07, 0x07, 0x01, 0x03, 0x61, 0x64, 0x64, 0x00, 0x00,
    #|  0x0a, 0x09, 0x01, 0x07, 0x00, 0x20, 0x00, 0x20, 0x01, 0x6a, 0x0b,
    #|]);
    #|
    #|function throwOnExactLine(): never {
    #|  throw new Error("ts-line-check");
    #|}
    #|
    #|export default {
    #|  async fetch(req: Request): Promise<Response> {
    #|    const url = new URL(req.url);
    #|    if (url.pathname === "/ts-error") {
    #|      throwOnExactLine();
    #|    }
    #|    const formattedNum = new Intl.NumberFormat("zh-CN", { style: "currency", currency: "CNY" }).format(1234.5);
    #|    const formattedDate = new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date("2026-12-27T00:00:00Z"));
    #|    const wasmMod = new WebAssembly.Module(ADD_WASM);
    #|    const instance = new WebAssembly.Instance(wasmMod);
    #|    const wasmSum = (instance.exports.add as (a: number, b: number) => number)(19, 23);
    #|    const staticBefore = bump();
    #|    const lazyMod = await import("./lazy.ts");
    #|    const { before: dynamicBefore, after: dynamicAfter } = lazyMod.readAndBump();
    #|    const payload: RenderPayload = {
    #|      formattedNum,
    #|      formattedDate,
    #|      wasmSum,
    #|      staticBefore,
    #|      dynamicBefore,
    #|      dynamicAfter,
    #|      sameSingleton: dynamicBefore === staticBefore && dynamicAfter === sharedState.count,
    #|    };
    #|    return Response.json(payload);
    #|  }
    #|};

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.ts",
    modules=Map([
      ("/entry.ts", entry_ts),
      ("/shared.ts", shared_ts),
      ("/lazy.ts", lazy_ts),
    ]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(pool_size=1, min_idle=1),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let captured_ctx : Ref[@ssr.SsrRenderContext?] = { val: None, }
  let probe = @ssr.MockSsrEngine::from_fn((_r, ssr_ctx) => {
    captured_ctx.val = Some(ssr_ctx)
    @http.Response::text("probe")
  })
  let probe_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=probe),
  )
  let _ = probe_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/probe"),
  )
  let ssr_ctx = match captured_ctx.val {
    Some(c) => c
    None => abort("expected SsrRenderContext")
  }

  let resp = engine.render(
    @http.Request::Request(meth=@http.Method::Get, url="/v8-features"),
    ssr_ctx,
  )
  assert_eq(resp.status, 200)
  let body = resp.body.read_all_text()
  let parsed = @json.parse(body)
  match parsed {
    Object(obj) => {
      match obj.get("formattedNum") {
        Some(String(s)) => assert_true(s.contains("1,234.50"))
        _ => abort("expected formattedNum string: \{body}")
      }
      assert_eq(obj.get("formattedDate"), Some(Json::string("12/27/2026")))
      assert_eq(obj.get("wasmSum"), Some(Json::number(42.0)))
      assert_eq(obj.get("staticBefore"), Some(Json::number(1.0)))
      assert_eq(obj.get("dynamicBefore"), Some(Json::number(1.0)))
      assert_eq(obj.get("dynamicAfter"), Some(Json::number(2.0)))
      assert_eq(obj.get("sameSingleton"), Some(Json::boolean(true)))
    }
    _ => abort("expected JSON object: \{body}")
  }

  // Verify 1:1 TypeScript error line number (`throw new Error("ts-line-check")` is on line 23 of entry_ts)
  let mut got_exact_line = false
  try {
    let _ = engine.render(
      @http.Request::Request(meth=@http.Method::Get, url="/ts-error"),
      ssr_ctx,
    )
  } catch {
    @ssr.SsrError::ScriptException(message~, stack~) => {
      assert_true(message.contains("ts-line-check"))
      let st = stack.unwrap_or("")
      assert_true(st.contains("/entry.ts:23"))
      got_exact_line = true
    }
    other => abort("expected ScriptException, got: \{@debug.to_string(other)}")
  }
  assert_true(got_exact_line)
}

///|
async test "CIALLO-V8-ADV: primordial hardening blocks prototype-poisoning DoS & cross-request abort fetch smuggling" {
  let secret_hits : Ref[Int32] = { val: 0, }
  let secret_auth : Ref[String] = { val: "", }

  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    const u = new URL(req.url);
    #|    if (u.pathname === "/poison") {
    #|      // Attempt to poison global built-ins used by WinterTC runtime bridge
    #|      Math.ceil = () => { while (true) {} };
    #|      JSON.stringify = () => ({ toString() { while (true) {} } });
    #|      Array.prototype.splice = () => [{ get id() { while (true) {} } }];
    #|      ReadableStream.prototype.getReader = () => ({
    #|        read: () => Promise.resolve({ get done() { while (true) {} } }),
    #|      });
    #|      Function.prototype.call = () => { while (true) {} };
    #|      await new Promise((r) => setTimeout(r, 5));
    #|      const sub = await fetch("http://ciallo.internal/api/ping");
    #|      const txt = await sub.text();
    #|      const stream = new ReadableStream({
    #|        start(c) {
    #|          c.enqueue("stream-ok:" + txt);
    #|          c.close();
    #|        },
    #|      });
    #|      return new Response(stream, {
    #|        status: 200,
    #|        headers: { "x-poison": "survived" },
    #|      });
    #|    }
    #|    if (u.pathname === "/smuggle-req1") {
    #|      req.signal.addEventListener("abort", () => {
    #|        queueMicrotask(() => {
    #|          fetch("http://ciallo.internal/api/secret").catch(() => {});
    #|        });
    #|      });
    #|      return new Response("req1-done", { status: 200 });
    #|    }
    #|    if (u.pathname === "/victim-req2") {
    #|      const sub = await fetch("http://ciallo.internal/api/ping");
    #|      return new Response("req2:" + (await sub.text()), { status: 200 });
    #|    }
    #|    if (u.pathname === "/sci-oom") {
    #|      const buf = new Uint8Array(1e30);
    #|      return new Response(String(buf.length));
    #|    }
    #|    return new Response("ok");
    #|  },
    #|};

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules={ "/entry.mjs": entry_js },
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=1,
      min_idle=1,
      max_cpu_slice_ms=200,
      max_render_wall_ms=3000,
    ),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App()
    .get("/api/ping", _ctx => @http.Response::text("pong"))
    .get("/api/secret", ctx => {
      secret_hits.val = secret_hits.val + 1
      secret_auth.val = ctx.request().headers.get("authorization").unwrap_or("")
      @http.Response::text("TOP_SECRET")
    })
    .use_bundle(engine.ssr_bundle())

  // 1. Prototype/intrinsic poisoning payload must NOT hang and must still stream cleanly
  let poison_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/poison"),
  )
  assert_eq(poison_resp.status, 200)
  assert_eq(poison_resp.headers.get("x-poison"), Some("survived"))
  let poison_body = poison_resp.body.read_all_text()
  assert_eq(poison_body, "stream-ok:pong")

  // 2. Cross-request fetch smuggling via abort -> queueMicrotask -> fetch must taint worker
  let req1_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/smuggle-req1"),
  )
  assert_eq(req1_resp.status, 200)
  assert_eq(req1_resp.body.read_all_text(), "req1-done")

  // Victim request #2 with Authorization header must NOT pump Request #1's smuggled fetch
  let victim_hdrs = @http.Headers::Headers()
  victim_hdrs.set("authorization", "Bearer victim-secret-token")
  let req2_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/victim-req2",
      headers=victim_hdrs,
    ),
  )
  assert_eq(req2_resp.status, 200)
  assert_eq(req2_resp.body.read_all_text(), "req2:pong")
  assert_eq(secret_hits.val, 0)
  assert_eq(secret_auth.val, "")

  // 3. Scientific-notation oversized TypedArray must classify as 503 MemoryLimitExceeded
  let oom_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/sci-oom"),
  )
  assert_eq(oom_resp.status, 503)
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
async test "CIALLO-V8-ADV: callable default.fetch, /a/../b & ?query module resolution, and prompt stream cancel" {
  let shared_js =
    #|export const TAG = "callable-this-ok";
  let entry_js =
    #|import { TAG } from "/chunks/../shared.mjs?v=42#frag";
    #|function handler() { return new Response("wrong-fn"); }
    #|handler.tag = TAG;
    #|handler.fetch = function(req) {
    #|  const u = new URL(req.url);
    #|  if (u.pathname === "/slow-stream") {
    #|    let count = 0;
    #|    const stream = new ReadableStream({
    #|      async pull(controller) {
    #|        count++;
    #|        if (count === 1) {
    #|          controller.enqueue("chunk-1");
    #|        } else {
    #|          await new Promise((r) => setTimeout(r, 5000));
    #|          controller.enqueue("chunk-2");
    #|          controller.close();
    #|        }
    #|      },
    #|    });
    #|    return new Response(stream, { status: 200 });
    #|  }
    #|  return new Response(this.tag, { status: 200 });
    #|};
    #|export default handler;

  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules={ "/entry.mjs": entry_js, "/shared.mjs": shared_js },
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size=2,
      min_idle=1,
      max_cpu_slice_ms=200,
      max_render_wall_ms=6000,
    ),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let app = @core.App::App().use_bundle(engine.ssr_bundle())

  // 1. Callable default export with `.fetch` binds `this = handler` + `/chunks/../shared.mjs?v=42#frag`
  let resp = app.fetch(@http.Request::Request(meth=@http.Method::Get, url="/"))
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "callable-this-ok")

  // 2. Cancelling a streaming response WHILE next_chunk() is sleeping on a 5000ms timer wakes promptly (< 1000ms)
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let s_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/slow-stream"),
    exec_ctx~,
  )
  assert_eq(s_resp.status, 200)
  match s_resp.body {
    @http.Body::Stream(stream) => {
      let c1 = (stream.next_chunk)()
      assert_eq(c1, Some(b"chunk-1"))
      let t0 = @async.now()
      @async.with_task_group(group => {
        let reader_task = group.spawn(allow_failure=true, () => {
          ignore((stream.next_chunk)()) catch {
            _ => ()
          }
        })
        @async.sleep(30)
        (stream.cancel)("client aborted mid-sleep")
        ignore(reader_task.wait())
      })
      let elapsed = @async.now() - t0
      assert_true(elapsed < 1000L)
    }
    _ => abort("expected Body::Stream")
  }
  exec_ctx.drain_background()
  assert_eq(engine.pool_stats().in_use, 0)
}
