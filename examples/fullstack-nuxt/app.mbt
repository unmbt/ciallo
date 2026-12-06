///|
pub(all) struct DemoPost {
  id : Int32
  slug : String
  title : String
}

///|
fn post_to_json(post : DemoPost) -> Json {
  Json::object({
    "id": Json::number(post.id.to_double()),
    "slug": Json::string(post.slug),
    "title": Json::string(post.title),
  })
}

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
fn json_response(status~ : Int32 = 200, body : Json) -> @http.Response {
  let headers = @http.Headers::Headers()
  headers.set("content-type", "application/json; charset=utf-8")
  headers.set("cache-control", "no-store")
  @http.Response::Response(
    status~,
    headers~,
    body=@http.Body::Text(body.stringify()),
  )
}

///|
pub fn api_info() -> @ciallo.OpenApiInfo {
  @ciallo.OpenApiInfo::OpenApiInfo(
    title="Ciallo + Nuxt 4 Fullstack Demo API",
    version="0.4.0",
    description="Interactive Ciallo API consumed by Nuxt 4 SSR (http://ciallo.internal loopback) and browser Vue 3.5 hydration",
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
    api.get(
      "/api/posts",
      _ctx => {
        let items : Array[Json] = []
        for p in posts {
          items.push(post_to_json(p))
        }
        json_response(Json::object({ "posts": Json::array(items) }))
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listPosts",
        summary="List posts for Nuxt 4 SSR & browser hydration",
        tags=["posts"],
      ),
    ),
  )

  ignore(
    api.post(
      "/api/posts",
      ctx => {
        let parsed = ctx.json()
        let title = match parsed {
          Object(obj) =>
            match obj.get("title") {
              Some(String(t)) => t.trim().to_owned()
              _ => ""
            }
          _ => ""
        }
        if title.is_empty() {
          raise @ciallo.HttpError::bad_request(
            "Field 'title' must be a non-empty string",
          )
        }
        let next_id = posts.length() + 1
        let created : DemoPost = {
          id: next_id,
          slug: slugify_title(title),
          title,
        }
        posts.push(created)
        json_response(
          status=201,
          Json::object({
            "post": post_to_json(created),
            "total_posts": Json::number(posts.length().to_double()),
          }),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="createPost",
        summary="Create a new post (invalidates interactive list on client)",
        tags=["posts"],
      ),
    ),
  )

  ignore(
    api.get(
      "/api/stats",
      _ctx => {
        json_response(
          Json::object({
            "total_posts": Json::number(posts.length().to_double()),
            "runtime": Json::string("ciallo-v0.4"),
          }),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="getSiteStats",
        summary="Get live site statistics for concurrent SSR fetch",
        tags=["stats"],
      ),
    ),
  )

  ignore(
    api.post(
      "/api/session",
      _ctx => {
        let cookie = @http.Cookie::Cookie(
          "session",
          "ciallo-demo-user",
          options=@http.CookieOptions::CookieOptions(
            path="/",
            http_only=true,
            same_site=@http.SameSite::Lax,
          ),
        )
        let headers = @http.Headers::Headers()
        headers.set("content-type", "application/json; charset=utf-8")
        @http.Response::Response(
          status=200,
          headers~,
          cookies=[cookie],
          body=@http.Body::Text("{\"authenticated\":true}"),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="loginDemoSession",
        summary="Set demo session cookie to demonstrate SWR anti-cache-poisoning bypass",
        tags=["session"],
      ),
    ),
  )

  ignore(
    api.delete(
      "/api/session",
      _ctx => {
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
        let headers = @http.Headers::Headers()
        headers.set("content-type", "application/json; charset=utf-8")
        @http.Response::Response(
          status=200,
          headers~,
          cookies=[clear],
          body=@http.Body::Text("{\"authenticated\":false}"),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="logoutDemoSession",
        summary="Clear demo session cookie to re-enable SWR caching",
        tags=["session"],
      ),
    ),
  )

  api
}

///|
/// Builds the cross-target (`native` + `js`, zero `#cfg`) Ciallo + Nuxt 4 fullstack app.
/// Includes CompressBundle, interactive REST API, OpenAPI 3.1 `/openapi.json`, Scalar `/docs`,
/// and SsrBundle with privacy-safe SWR on `/` and immutable static serving on `/_nuxt/*`.
pub fn build_fullstack_app(
  ssr_engine~ : &@ssr.SsrEngine,
  assets? : &@static.AssetSource,
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
) -> @ciallo.App raise @ciallo.AppBuildError {
  let api = build_api_plugin()
  let openapi_json = api.openapi_document(api_info()).to_json().stringify()
  let docs_html = @ciallo.scalar_html(
    title="Ciallo + Nuxt 4 API Docs",
    spec_url="/openapi.json",
  )

  let app = @ciallo.App::App()
    .use_bundle(@compress.CompressBundle::CompressBundle())
    .use_plugin(api)

  ignore(
    app.get("/openapi.json", _ctx => {
      let headers = @http.Headers::Headers()
      headers.set("content-type", "application/json; charset=utf-8")
      @http.Response::Response(
        status=200,
        headers~,
        body=@http.Body::Text(openapi_json),
      )
    }),
  )
  ignore(
    app.get("/docs", _ctx => {
      let headers = @http.Headers::Headers()
      headers.set("content-type", "text/html; charset=utf-8")
      @http.Response::Response(
        status=200,
        headers~,
        body=@http.Body::Text(docs_html),
      )
    }),
  )

  app.use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=ssr_engine,
      assets?,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr(
          "/",
          ttl_secs=60,
          stale_while_revalidate_secs=300,
        ),
      ]),
    ),
  )
}
