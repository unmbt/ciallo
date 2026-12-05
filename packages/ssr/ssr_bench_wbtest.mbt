///|
test "bench ssr swr memory kv cache hit and route rule dispatch" (b : @bench.T) {
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="https://ciallo.dev/posts/welcome?lang=en",
  ) catch {
    _ => abort("bench request failed")
  }
  let html = "<!doctype html><html lang=\"en\"><body><main><h1>Ciallo SSR SWR Benchmark</h1>" +
    "<p>Cached full-stack page response served from MemoryKv</p>".repeat(8) +
    "</main></body></html>"
  let opts = SsrOptions::SsrOptions(route_rules=[
    SsrRouteRule::prerender("/about"),
    SsrRouteRule::swr("/posts/*", ttl_secs=60, stale_while_revalidate_secs=300),
    SsrRouteRule::dynamic("/stream"),
  ])
  let stored_at_ms = 1_700_000_000_000L
  let now_ms = stored_at_ms + 5_000L
  let page : CachedPage = {
    status: 200,
    stored_at_ms,
    headers: [
      ("content-type", "text/html; charset=utf-8"),
      ("cache-control", "public, max-age=60"),
    ],
    body: @utf8.encode(html),
  }
  let swr_prefix = "\{opts.cache_key_prefix}swr:"
  let cache_key = build_cache_key(
    swr_prefix,
    "/posts/welcome",
    "lang=en",
    req.headers,
    [],
  )
  let encoded = encode_cached_page(page)
  let mem_store : Map[String, String] = Map([(cache_key, encoded)])

  b.bench(name="ssr::swr_memory_kv_hit", () => {
    let norm_path = @static.safe_normalize_path(req.url.path[:]).unwrap_or("/")
    if !is_api_path(norm_path, opts.api_prefixes) {
      let (mode, vary_headers) = match_route_rule(req.url, opts)
      match mode {
        SsrRenderMode::Swr(ttl_secs~, ..) if is_request_cache_eligible(
            req, vary_headers,
          ) => {
          let key = build_cache_key(
            swr_prefix,
            norm_path,
            req.url.raw_query,
            req.headers,
            vary_headers,
          )
          match mem_store.get(key) {
            Some(raw) =>
              match decode_cached_page(raw) {
                Some(decoded) => {
                  let age_ms = now_ms - decoded.stored_at_ms
                  let fresh_ms = ttl_secs.to_int64() * 1000L
                  if age_ms < fresh_ms {
                    b.keep(decoded.to_response("HIT"))
                  }
                }
                None => ()
              }
            None => ()
          }
        }
        _ => ()
      }
    }
  })

  b.bench(name="ssr::match_route_rule", () => {
    b.keep(match_route_rule(req.url, opts))
  })
}
