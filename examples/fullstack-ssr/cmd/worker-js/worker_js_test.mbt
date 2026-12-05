///|
/// Inline WinterTC fetch handler fixture for `moon test --target js` (which executes
/// out of `_build/js/debug/test/...`). Note: `worker.mjs` and the CI Node/Bun smoke
/// tests import and exercise the real shared `frontend/server/entry.mjs` (including
/// `node:async_hooks` `AsyncLocalStorage`) directly via `create_fetch`.
extern "js" fn js_make_wintertc_ssr_entry() -> @ssr.JsFetchHandler =
  #| () => ({
  #|   async fetch(req, env) {
  #|     const url = new URL(req.url);
  #|     const viewer = url.searchParams.get("viewer") || "guest";
  #|     const fetcher = env && typeof env.fetch === "function" ? env.fetch : fetch;
  #|     if (url.pathname === "/stream") {
  #|       const posts = (await (await fetcher("http://ciallo.internal/api/posts")).json()).posts;
  #|       const enc = new TextEncoder();
  #|       const chunks = [
  #|         `<!doctype html><section id="shell">Loading feed for ${viewer}...</section>`,
  #|         `<template id="B:0"><ul>${posts.map(p => `<li>${p.title}</li>`).join("")}</ul></template>`,
  #|       ];
  #|       let i = 0;
  #|       const stream = new ReadableStream({
  #|         pull(c) { if (i < chunks.length) c.enqueue(enc.encode(chunks[i++])); else c.close(); },
  #|       });
  #|       return new Response(stream, { status: 200, headers: { "content-type": "text/html; charset=utf-8", "x-ssr-mode": "stream" } });
  #|     }
  #|     const [postsResp, statsResp] = await Promise.all([
  #|       fetcher("http://ciallo.internal/api/posts").then(r => r.json()),
  #|       fetcher("http://ciallo.internal/api/stats").then(r => r.json()),
  #|     ]);
  #|     const items = postsResp.posts.map(p => `<li>${p.title}</li>`).join("");
  #|     return new Response(
  #|       `<!doctype html><main data-viewer="${viewer}" data-runtime="${statsResp.runtime}"><h1>Ciallo WinterTC SSR (${statsResp.total_posts} posts)</h1><ul>${items}</ul></main>`,
  #|       { status: 200, headers: { "content-type": "text/html; charset=utf-8", "x-ssr-viewer": viewer } },
  #|     );
  #|   },
  #| })

///|
async test "TASK-6.2 (js JsNativeModuleEngine): Promise.all loopback fetch and Streaming Suspense on V8/Bun" {
  let engine = @ssr.JsNativeModuleEngine::from_esm_handler(
    js_make_wintertc_ssr_entry(),
  )
  let app = @ssr_demo.build_fullstack_app(ssr_engine=engine)

  let home = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=edge"),
  )
  assert_eq(home.status, 200)
  assert_eq(home.headers.get("x-ssr-viewer"), Some("edge"))
  let html = home.body.read_all_text()
  assert_true(html.contains("Ciallo WinterTC SSR (2 posts)"))
  assert_true(html.contains("Zero-Copy QuickJS Bytecode Pool"))
  assert_true(html.contains("data-viewer=\"edge\""))

  let stream_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/stream?viewer=edge-stream",
    ),
  )
  assert_eq(stream_resp.status, 200)
  assert_eq(stream_resp.headers.get("x-ssr-mode"), Some("stream"))
  let stream_html = stream_resp.body.read_all_text()
  assert_true(stream_html.contains("Loading feed for edge-stream..."))
  assert_true(stream_html.contains("<template id=\"B:0\">"))
}
