///|
test "bench qjs worker cold start from embedded bytecode (rom_data=true)" (
  b : @bench.T,
) {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    return new Response("<h1>Hello</h1>", { headers: { "content-type": "text/html" } });
    #|  }
    #|};
  let bc = match compile_module_bytecode_standalone(entry_js, "/entry.mjs") {
    Ok(bytes) => bytes
    Err(e) => abort(e)
  }
  let als_bc = match
    compile_module_bytecode_standalone(
      @wintertc.node_async_hooks_esm_source, "node:async_hooks",
    ) {
    Ok(bytes) => bytes
    Err(e) => abort(e)
  }
  let source = WorkerSource::EmbeddedBytecode(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", bc)]),
    async_hooks_bytecode=als_bc,
  )
  let opts = QjsPoolOptions::QjsPoolOptions()
  b.bench(name="qjs::worker_cold_start/embedded_rom", () => {
    let w = match QjsWorker::create(source, opts) {
      Ok(worker) => worker
      Err(e) => abort(e)
    }
    w.destroy()
  })
}

///|
test "bench qjs ssr render latency: light page vs 500-node HTML tree" (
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
    #|      return new Response("<!doctype html><html><body><h1>Hello QJS</h1></body></html>", {
    #|        status: 200,
    #|        headers: { "content-type": "text/html; charset=utf-8" },
    #|      });
    #|    }
    #|    let items = "";
    #|    for (let i = 0; i < count; i++) {
    #|      items += `<li data-id="${i}"><strong>Item #${i}</strong> <span>${escapeHtml("Ciallo <SSR> & QJS " + i)}</span></li>`;
    #|    }
    #|    return new Response(`<!doctype html><html><body><ul>${items}</ul></body></html>`, {
    #|      status: 200,
    #|      headers: { "content-type": "text/html; charset=utf-8" },
    #|    });
    #|  }
    #|};
  let source = WorkerSource::EsmSources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
  )
  let opts = QjsPoolOptions::QjsPoolOptions()
  let w = match QjsWorker::create(source, opts) {
    Ok(worker) => worker
    Err(e) => abort(e)
  }
  defer w.destroy()

  let run_one = fn(url : String) -> Int32 {
    let req_id = w.next_req_id
    w.next_req_id = w.next_req_id + 1
    let p = w.with_cpu_slice(500, () => {
      let meth_v = w.ctx.new_string("GET")
      let url_v = w.ctx.new_string(url)
      let hdr_v = w.ctx.new_string("[]")
      let body_v = w.ctx.new_uint8_array(b"")
      let id_v = w.ctx.new_int32(req_id)
      let env_v = w.ctx.new_string("{}")
      defer {
        env_v.destroy()
        id_v.destroy()
        body_v.destroy()
        hdr_v.destroy()
        url_v.destroy()
        meth_v.destroy()
      }
      w.helpers.invoke_fetch.call(w.ctx, w.helpers.rt_obj, [
        w.entry_fetch,
        w.entry_this,
        meth_v,
        url_v,
        hdr_v,
        body_v,
        id_v,
        env_v,
      ])
    })
    defer p.destroy()
    ignore(w.drain_microtasks(500, opts))
    let resp = w.ctx.promise_result(p)
    defer resp.destroy()
    let n = match w.inspect_js_response(resp, 500, opts) {
      Ok(InspectedJsResponse::Buffered(body~, ..)) => body.length()
      _ => abort("expected buffered response")
    }
    ignore(w.reset_request_state(req_id))
    n
  }

  for _ in 0..<20 {
    ignore(run_one("http://ciallo.internal/"))
    ignore(run_one("http://ciallo.internal/?n=500"))
  }

  b.bench(name="qjs::ssr_render/light_html", () => {
    b.keep(run_one("http://ciallo.internal/"))
  })
  b.bench(name="qjs::ssr_render/tree_500_nodes", () => {
    b.keep(run_one("http://ciallo.internal/?n=500"))
  })
}
