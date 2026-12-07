///|
async test "ISR revalidate_path invalidates all query/vary variants across SWR and in-memory Prerender" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let version : Ref[Int32] = { val: 1, }

  let engine : FnSsrEngine = {
    name: "isr-path-engine",
    render_fn: (req, _ctx) => {
      let lang = req.headers.get("accept-language").unwrap_or("en")
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      @http.Response::text(
        "v\{version.val}:\{req.url.path}?\{req.url.raw_query}:\{lang}",
        headers=h,
      )
    },
  }

  let swr_bundle = @ssr.SsrBundle::SsrBundle(
    engine~,
    kv~,
    options=@ssr.SsrOptions::SsrOptions(route_rules=[
      @ssr.SsrRouteRule::swr(
        "/posts/*",
        ttl_secs=60,
        stale_while_revalidate_secs=300,
        cache_vary_headers=["accept-language"],
      ),
    ]),
  )
  let app = @core.App::App(clock~).use_bundle(swr_bundle)

  // Populate 3 variants of /posts/42 (different query + Vary) and 1 unrelated /posts/99
  let h_en = @http.Headers::Headers(entries=[("accept-language", "en")])
  let h_ja = @http.Headers::Headers(entries=[("accept-language", "ja")])
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42",
      headers=h_en,
    ),
  )
  assert_eq(r1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42?page=2",
      headers=h_en,
    ),
  )
  assert_eq(r2.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let r3 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42",
      headers=h_ja,
    ),
  )
  assert_eq(r3.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let r_other = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/99",
      headers=h_en,
    ),
  )
  assert_eq(r_other.headers.get("x-ciallo-ssr-cache"), Some("MISS"))

  // Verify HIT before revalidation
  let hit1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42",
      headers=h_en,
    ),
  )
  assert_eq(hit1.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(hit1.body.read_all_text(), "v1:/posts/42?:en")

  // Bump upstream version & revalidate /posts/42 (passing ?query#fragment must still strip to /posts/42)
  version.val = 2
  let invalidated = swr_bundle.revalidate_path("/posts/42?page=2#section")
  assert_eq(invalidated, 3)

  // All 3 variants of /posts/42 must MISS and render v2
  let miss1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42",
      headers=h_en,
    ),
  )
  assert_eq(miss1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(miss1.body.read_all_text(), "v2:/posts/42?:en")

  let miss2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42?page=2",
      headers=h_en,
    ),
  )
  assert_eq(miss2.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(miss2.body.read_all_text(), "v2:/posts/42?page=2:en")

  let miss3 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/42",
      headers=h_ja,
    ),
  )
  assert_eq(miss3.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(miss3.body.read_all_text(), "v2:/posts/42?:ja")

  // Unrelated /posts/99 must still HIT v1
  let hit_other = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/99",
      headers=h_en,
    ),
  )
  assert_eq(hit_other.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(hit_other.body.read_all_text(), "v1:/posts/99?:en")

  // Also verify in-memory Prerender mode without KvStore
  let mem_bundle = @ssr.SsrBundle::SsrBundle(
    engine~,
    options=@ssr.SsrOptions::SsrOptions(route_rules=[
      @ssr.SsrRouteRule::prerender("/static-doc"),
    ]),
  )
  let mem_app = @core.App::App(clock~).use_bundle(mem_bundle)
  let m1 = mem_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/static-doc"),
  )
  assert_eq(m1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let m2 = mem_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/static-doc"),
  )
  assert_eq(m2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  version.val = 3
  assert_eq(mem_bundle.revalidate_path("/static-doc"), 1)
  let m3 = mem_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/static-doc"),
  )
  assert_eq(m3.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(m3.body.read_all_text(), "v3:/static-doc?:en")
}

///|
async test "ISR revalidate_tag invalidates tagged entries across instances and blocks stale SingleFlight writeback" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=2_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let version : Ref[Int32] = { val: 1, }

  let engine : FnSsrEngine = {
    name: "isr-tag-engine",
    render_fn: (req, _ctx) => {
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      if req.url.path == "/products/99" || req.url.path == "/catalog" {
        h.set("x-ciallo-cache-tag", "catalog, product:99")
      } else {
        h.set("x-ciallo-cache-tag", "other")
      }
      @http.Response::text("v\{version.val}:\{req.url.path}", headers=h)
    },
  }

  let bundle_a = @ssr.SsrBundle::SsrBundle(
    engine~,
    kv~,
    options=@ssr.SsrOptions::SsrOptions(
      route_rules=[
        @ssr.SsrRouteRule::swr(
          "/*",
          ttl_secs=120,
          stale_while_revalidate_secs=60,
        ),
      ],
      persist_isr_index=true,
    ),
  )
  // Second instance sharing the same KvStore (multi-node invalidation)
  let bundle_b = @ssr.SsrBundle::SsrBundle(
    engine~,
    kv~,
    options=@ssr.SsrOptions::SsrOptions(
      route_rules=[
        @ssr.SsrRouteRule::swr(
          "/*",
          ttl_secs=120,
          stale_while_revalidate_secs=60,
        ),
      ],
      persist_isr_index=true,
    ),
  )
  let app_a = @core.App::App(clock~).use_bundle(bundle_a)

  ignore(
    app_a.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/products/99"),
    ),
  )
  ignore(
    app_a.fetch(@http.Request::Request(meth=@http.Method::Get, url="/catalog")),
  )
  ignore(
    app_a.fetch(@http.Request::Request(meth=@http.Method::Get, url="/about")),
  )

  let hit = app_a.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/products/99"),
  )
  assert_eq(hit.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(hit.body.read_all_text(), "v1:/products/99")

  // Revalidate via bundle_b using shared KvStore reverse index
  version.val = 2
  let count = bundle_b.revalidate_tag("product:99")
  assert_eq(count, 2)

  let p_miss = app_a.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/products/99"),
  )
  assert_eq(p_miss.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(p_miss.body.read_all_text(), "v2:/products/99")

  let c_miss = app_a.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/catalog"),
  )
  assert_eq(c_miss.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(c_miss.body.read_all_text(), "v2:/catalog")

  // Untouched tag still HITs v1
  let about_hit = app_a.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(about_hit.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(about_hit.body.read_all_text(), "v1:/about")

  // Stale SingleFlight race: render v1 starts, revalidate_tag runs mid-render,
  // stale v1 must NOT populate cache (returns BYPASS), next request renders v2!
  let race_ver : Ref[Int32] = { val: 1, }
  let started = @async.Cond::Cond()
  let resume_render = @async.Cond::Cond()
  let did_start : Ref[Bool] = { val: false, }
  let can_finish : Ref[Bool] = { val: false, }
  let race_engine : FnSsrEngine = {
    name: "isr-race-engine",
    render_fn: (_req, _ctx) => {
      let snap = race_ver.val
      if snap == 1 {
        did_start.val = true
        started.broadcast()
        while !can_finish.val {
          resume_render.wait()
        }
      }
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html")
      h.set("x-ciallo-cache-tag", "race-item")
      @http.Response::text("race-v\{snap}", headers=h)
    },
  }
  let race_kv = @runtime.MemoryKv::MemoryKv(clock~)
  let race_bundle = @ssr.SsrBundle::SsrBundle(
    engine=race_engine,
    kv=race_kv,
    options=@ssr.SsrOptions::SsrOptions(route_rules=[
      @ssr.SsrRouteRule::swr(
        "/race",
        ttl_secs=120,
        stale_while_revalidate_secs=60,
      ),
    ]),
  )
  let race_app = @core.App::App(clock~).use_bundle(race_bundle)
  let first_cache_hdr : Ref[String?] = { val: None, }
  let first_body : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let resp = race_app.fetch(
        @http.Request::Request(meth=@http.Method::Get, url="/race"),
      )
      first_cache_hdr.val = resp.headers.get("x-ciallo-ssr-cache")
      first_body.val = resp.body.read_all_text()
    })
    while !did_start.val {
      started.wait()
    }
    // Mutate state & invalidate while first render is still in flight
    race_ver.val = 2
    ignore(race_bundle.revalidate_tag("race-item"))
    can_finish.val = true
    resume_render.broadcast()
  })
  // First stale render completed with BYPASS (did not poison cache)
  assert_eq(first_body.val, "race-v1")
  assert_eq(first_cache_hdr.val, Some("BYPASS"))

  // Subsequent request must MISS and render fresh v2, then HIT v2
  let fresh = race_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/race"),
  )
  assert_eq(fresh.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(fresh.body.read_all_text(), "race-v2")
  let fresh_hit = race_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/race"),
  )
  assert_eq(fresh_hit.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(fresh_hit.body.read_all_text(), "race-v2")
}
