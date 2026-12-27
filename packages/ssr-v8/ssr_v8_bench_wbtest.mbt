///|
test "bench v8 worker cold start: bare vs Heap Snapshot vs Snapshot + Module Code Cache" (
  b : @bench.T,
) {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    return new Response("<h1>Hello V8</h1>", { headers: { "content-type": "text/html" } });
    #|  }
    #|};
  let source : WorkerSource = {
    entry_specifier: "/entry.mjs",
    modules: Map([("/entry.mjs", @utf8.encode(entry_js))]),
  }

  let opts_bare = V8PoolOptions::V8PoolOptions(
    enable_snapshot=false,
    enable_code_cache=false,
  )
  let warm_bare : V8WarmCache = {
    warmed: false,
    snapshot: None,
    module_caches: Map([]),
  }
  ignore(warm_bare.ensure_warmed(source, opts_bare))

  let opts_snap = V8PoolOptions::V8PoolOptions(
    enable_snapshot=true,
    enable_code_cache=false,
  )
  let warm_snap : V8WarmCache = {
    warmed: false,
    snapshot: None,
    module_caches: Map([]),
  }
  ignore(warm_snap.ensure_warmed(source, opts_snap))

  let opts_both = V8PoolOptions::V8PoolOptions(
    enable_snapshot=true,
    enable_code_cache=true,
  )
  let warm_both : V8WarmCache = {
    warmed: false,
    snapshot: None,
    module_caches: Map([]),
  }
  ignore(warm_both.ensure_warmed(source, opts_both))

  b.bench(name="v8::worker_cold_start/bare", () => {
    let w = match V8Worker::create(source, warm_bare, opts_bare) {
      Ok(worker) => worker
      Err(e) => abort(e)
    }
    w.destroy()
  })

  b.bench(name="v8::worker_cold_start/snapshot", () => {
    let w = match V8Worker::create(source, warm_snap, opts_snap) {
      Ok(worker) => worker
      Err(e) => abort(e)
    }
    w.destroy()
  })

  b.bench(name="v8::worker_cold_start/snapshot_plus_code_cache", () => {
    let w = match V8Worker::create(source, warm_both, opts_both) {
      Ok(worker) => worker
      Err(e) => abort(e)
    }
    w.destroy()
  })
}

///|
test "bench v8 ssr render latency: light page vs 500-node HTML tree" (
  b : @bench.T,
) {
  let entry_js =
    #|function escapeHtml(s) {
    #|  return String(s)
    #|    .replace(/&/g, "&amp;")
    #|    .replace(/</g, "&lt;")
    #|    .replace(/>/g, "&gt;")
    #|    .replace(/"/g, "&quot;");
    #|}
    #|export default {
    #|  fetch(req) {
    #|    const url = new URL(req.url);
    #|    const count = Number(url.searchParams.get("n") || "0");
    #|    if (count <= 0) {
    #|      return new Response("<!doctype html><html><body><h1>Hello V8</h1></body></html>", {
    #|        status: 200,
    #|        headers: { "content-type": "text/html; charset=utf-8" },
    #|      });
    #|    }
    #|    let items = "";
    #|    for (let i = 0; i < count; i++) {
    #|      items += `<li data-id="${i}"><strong>Item #${i}</strong> <span>${escapeHtml("Ciallo <SSR> & V8 " + i)}</span></li>`;
    #|    }
    #|    return new Response(`<!doctype html><html><body><ul>${items}</ul></body></html>`, {
    #|      status: 200,
    #|      headers: { "content-type": "text/html; charset=utf-8" },
    #|    });
    #|  }
    #|};
  let source : WorkerSource = {
    entry_specifier: "/entry.mjs",
    modules: Map([("/entry.mjs", @utf8.encode(entry_js))]),
  }
  let opts = V8PoolOptions::V8PoolOptions(
    enable_snapshot=true,
    enable_code_cache=true,
  )
  let warm : V8WarmCache = {
    warmed: false,
    snapshot: None,
    module_caches: Map([]),
  }
  let w = match V8Worker::create(source, warm, opts) {
    Ok(worker) => worker
    Err(e) => abort(e)
  }
  defer w.destroy()

  let run_one = fn(url : String) -> Int32 {
    let req_id = w.next_req_id
    w.next_req_id = w.next_req_id + 1
    let step = fn() -> Int32 raise @v8.V8Error {
      let meth_v = w.ctx.new_string("GET")
      defer meth_v.dispose()
      let url_v = w.ctx.new_string(url)
      defer url_v.dispose()
      let hdr_v = w.ctx.new_string("[]")
      defer hdr_v.dispose()
      let body_v = w.ctx.new_uint8_array(b"")
      defer body_v.dispose()
      let id_v = w.ctx.new_int32(req_id)
      defer id_v.dispose()
      let env_v = w.ctx.new_string("{}")
      defer env_v.dispose()
      let p = w.helpers.invoke_fetch.call(
        w.ctx,
        w.helpers.rt_obj,
        [w.entry_fetch, w.entry_this, meth_v, url_v, hdr_v, body_v, id_v, env_v],
        timeout_ms=500,
      )
      defer p.dispose()
      w.ctx.perform_microtask_checkpoint(timeout_ms=500)
      let resp = p.promise_result(w.ctx)
      defer resp.dispose()
      match w.inspect_js_response(resp, 500, opts) {
        Ok(InspectedV8Response::Buffered(body~, ..)) => body.length()
        _ => abort("expected buffered response")
      }
    }
    let n = step() catch { e => abort("bench render failed: \{e}") }
    ignore(w.reset_request_state(req_id))
    n
  }

  // Warm up TurboFan JIT
  for _ in 0..<50 {
    ignore(run_one("http://ciallo.internal/"))
    ignore(run_one("http://ciallo.internal/?n=500"))
  }

  b.bench(name="v8::ssr_render/light_html", () => {
    b.keep(run_one("http://ciallo.internal/"))
  })
  b.bench(name="v8::ssr_render/tree_500_nodes", () => {
    b.keep(run_one("http://ciallo.internal/?n=500"))
  })
}
