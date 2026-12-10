///|
fn slugify_title(raw : String) -> String {
  let sb = StringBuilder(capacity=raw.length())
  let mut last_dash = true
  for ch in raw.to_lower() {
    let is_alnum = (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')
    if is_alnum {
      sb.write_char(ch)
      last_dash = false
    } else if !last_dash {
      sb.write_char('-')
      last_dash = true
    }
  }
  let s = sb.to_string()
  let trimmed = if s.has_suffix("-") {
    s[:s.length() - 1].to_owned()
  } else {
    s
  }
  if trimmed.is_empty() {
    "post"
  } else {
    trimmed
  }
}

///|
pub fn api_info() -> @ciallo.OpenApiInfo {
  @ciallo.OpenApiInfo::OpenApiInfo(
    title="Ciallo + Vinext (React 19) Fullstack Demo API",
    version="0.4.0",
    description="Interactive Ciallo API consumed by Vinext React 19 Streaming Suspense SSR (http://ciallo.internal loopback) and Client Components",
  )
}

///|
pub fn build_api_plugin() -> @ciallo.App raise @ciallo.AppBuildError {
  let posts : Array[DemoPost] = [
    { id: 1, slug: "wintertc-ssr", title: "WinterTC Dual-Track SSR", },
    { id: 2, slug: "quickjs-rom", title: "Zero-Copy QuickJS Bytecode Pool", },
  ]
  let api = @ciallo.App::App()

  ignore(
    api.get_typed(
      "/api/posts",
      ctx => {
        ctx.set_header("cache-control", "no-store")
        PostListResp::{ posts: posts.copy(), }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listPosts",
        summary="List posts for Vinext React 19 SSR & browser hydration",
        tags=["posts"],
      ),
    ),
  )

  ignore(
    api.post_typed(
      "/api/posts",
      status=201,
      (ctx, req : CreatePostReq) => {
        let title = req.title.trim().to_owned()
        if title.is_empty() {
          raise @ciallo.HttpError::unprocessable([
            {
              path: "/title",
              message: "Field 'title' must not be whitespace only",
              expected: "non-empty string",
            },
          ])
        }
        ctx.set_header("cache-control", "no-store")
        let next_id = posts.length() + 1
        let created : DemoPost = {
          id: next_id,
          slug: slugify_title(title),
          title,
        }
        posts.push(created)
        CreatePostResp::{ post: created, total_posts: posts.length(), }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="createPost",
        summary="Create a new post from React Client Component",
        tags=["posts"],
      ),
    ),
  )

  ignore(
    api.get_typed(
      "/api/stats",
      ctx => {
        ctx.set_header("cache-control", "no-store")
        SiteStatsResp::{ total_posts: posts.length(), runtime: "ciallo-v0.4", }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="getSiteStats",
        summary="Get live site statistics for concurrent SSR fetch",
        tags=["stats"],
      ),
    ),
  )

  ignore(
    api.get_typed(
      "/api/slow-posts",
      ctx => {
        let q : SlowPostsQuery = ctx.query_as()
        let delay_ms = q.delay.unwrap_or(20)
        if delay_ms > 0 {
          @async.sleep(delay_ms)
        }
        ctx.set_header("cache-control", "no-store")
        SlowPostListResp::{ posts: posts.copy(), delay_ms, }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listSlowPosts",
        summary="Delayed posts endpoint to visibly demonstrate React 19 <Suspense> streaming",
        tags=["posts"],
      ).with_query((None : SlowPostsQuery?)),
    ),
  )

  ignore(
    api.post(
      "/api/session",
      ctx => {
        let cookie = @http.Cookie::Cookie(
          "session",
          "ciallo-demo-user",
          options=@http.CookieOptions::CookieOptions(
            path="/",
            http_only=true,
            same_site=@http.SameSite::Lax,
          ),
        )
        ctx.set_cookie(cookie)
        ctx.json_response(
          ToJson::to_json(SessionStatusResp::{ authenticated: true, }),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="loginDemoSession",
        summary="Set demo session cookie read by Vinext next/headers cookies()",
        tags=["session"],
        response_schema=@schema.schema_ref_of((None : SessionStatusResp?)),
      ),
    ),
  )

  ignore(
    api.delete_typed(
      "/api/session",
      ctx => {
        let clear = @http.Cookie::Cookie(
          "session",
          "",
          options=@http.CookieOptions::CookieOptions(
            path="/",
            max_age=0L,
            http_only=true,
            same_site=@http.SameSite::Lax,
          ),
        )
        ctx.set_cookie(clear)
        SessionStatusResp::{ authenticated: false, }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="logoutDemoSession",
        summary="Clear demo session cookie",
        tags=["session"],
      ),
    ),
  )

  api
}

///|
/// Builds the cross-target (`native` + `js`, zero `#cfg`) Ciallo + Vinext React 19 fullstack app.
pub fn build_fullstack_app(
  ssr_engine~ : &@ssr.SsrEngine,
  assets? : &@static.AssetSource,
  ssr_lifecycle? : &@ciallo.Lifecycle,
  ssr_health_check? : &@ciallo.HealthCheck,
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
) -> @ciallo.App raise @ciallo.AppBuildError {
  let api = build_api_plugin()
  let openapi_json = api.openapi_document(api_info()).to_json().stringify()
  let docs_html = @ciallo.scalar_html(
    title="Ciallo + Vinext React 19 API Docs",
    spec_url="/openapi.json",
  )

  let app = @ciallo.App::App()
    .use_bundle(@compress.CompressBundle::CompressBundle())
    .use_plugin(api)

  ignore(
    app.get(
      "/openapi.json",
      _ctx => {
        let headers = @http.Headers::Headers()
        headers.set("content-type", "application/json; charset=utf-8")
        @http.Response::Response(
          status=200,
          headers~,
          body=@http.Body::Text(openapi_json),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(hide_from_openapi=true),
    ),
  )
  ignore(
    app.get(
      "/docs",
      _ctx => {
        let headers = @http.Headers::Headers()
        headers.set("content-type", "text/html; charset=utf-8")
        @http.Response::Response(
          status=200,
          headers~,
          body=@http.Body::Text(docs_html),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(hide_from_openapi=true),
    ),
  )

  app.use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=ssr_engine,
      assets?,
      kv~,
      lifecycle?=ssr_lifecycle,
      health_check?=ssr_health_check,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr(
          "/",
          ttl_secs=60,
          stale_while_revalidate_secs=300,
        ),
        @ssr.SsrRouteRule::dynamic("/stream"),
      ]),
    ),
  )
}
