///|
async test "OpenApiDocsBundle serves lazy-cached /openapi.json and /docs regardless of mount order and hides self" {
  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="Demo Service",
    version="1.0.0",
    description="Wave 2 OpenAPI docs test",
  )
  let sub = @core.App::App().get(
    "/items/:id",
    options=@core.RouteOptions::RouteOptions(
      operation_id="getItem",
      summary="Get item by ID",
    ),
    ctx => ctx.text_response("ok"),
  )

  // Register OpenApiDocsBundle BEFORE routes and mounts to verify order independence
  let app = @core.App::App()
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          title="Demo Docs Title",
          script_url="/vendor/scalar.js",
        ),
      ),
    )
    .get(
      "/health",
      options=@core.RouteOptions::RouteOptions(operation_id="getHealth"),
      ctx => ctx.text_response("ok"),
    )
    .mount("/api/v1", sub)

  // First request generates & caches spec
  let spec_resp1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  )
  assert_eq(spec_resp1.status, 200)
  assert_eq(
    spec_resp1.headers.get("content-type"),
    Some("application/json; charset=utf-8"),
  )
  let spec_text1 = spec_resp1.body.read_all_text()
  let parsed = @json.parse(spec_text1)
  guard parsed is Object(root) else { abort("expected JSON object") }
  guard root.get("paths") is Some(Object(paths)) else {
    abort("expected paths object")
  }
  assert_true(paths.contains("/health"))
  assert_true(paths.contains("/api/v1/items/{id}"))
  // Both docs endpoints must be hidden from OpenAPI paths
  assert_false(paths.contains("/openapi.json"))
  assert_false(paths.contains("/docs"))

  // Second request hits cache and returns identical payload
  let spec_resp2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  )
  assert_eq(spec_resp2.status, 200)
  assert_eq(spec_resp2.body.read_all_text(), spec_text1)

  // Scalar UI endpoint
  let docs_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/docs"),
  )
  assert_eq(docs_resp.status, 200)
  assert_eq(
    docs_resp.headers.get("content-type"),
    Some("text/html; charset=utf-8"),
  )
  let html = docs_resp.body.read_all_text()
  assert_true(html.contains("<title>Demo Docs Title</title>"))
  assert_true(html.contains("data-url=\"/openapi.json\""))
  assert_true(html.contains("src=\"/vendor/scalar.js\""))
}

///|
async test "OpenApiDocsBundle enabled=false mounts no routes and custom paths work" {
  let info = @openapi.OpenApiInfo::OpenApiInfo(title="Hidden", version="0.1.0")
  let disabled_app = @core.App::App()
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          enabled=false,
        ),
      ),
    )
    .get("/ping", ctx => ctx.text_response("pong"))

  let r_spec = disabled_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  )
  assert_eq(r_spec.status, 404)
  let r_docs = disabled_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/docs"),
  )
  assert_eq(r_docs.status, 404)

  // Custom paths
  let custom_app = @core.App::App()
    .get("/ping", ctx => ctx.text_response("pong"))
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          spec_path="/api/spec.json",
          docs_path="/api/reference",
        ),
      ),
    )
  let c_spec = custom_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/spec.json",
    ),
  )
  assert_eq(c_spec.status, 200)
  let c_docs = custom_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/reference",
    ),
  )
  assert_eq(c_docs.status, 200)
  assert_true(
    c_docs.body.read_all_text().contains("data-url=\"/api/spec.json\""),
  )
}

///|
async test "OpenApiDocsBundle rejects empty or colliding paths at build time" {
  let info = @openapi.OpenApiInfo::OpenApiInfo(title="Err", version="0.1.0")
  let empty_spec = try {
    ignore(
      @core.App::App().use_bundle(
        @core.OpenApiDocsBundle::OpenApiDocsBundle(
          options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
            info~,
            spec_path="",
          ),
        ),
      ),
    )
    false
  } catch {
    @core.AppBuildError::InvalidPattern(..) => true
    _ => false
  }
  assert_true(empty_spec)

  let same_path = try {
    ignore(
      @core.App::App().use_bundle(
        @core.OpenApiDocsBundle::OpenApiDocsBundle(
          options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
            info~,
            spec_path="/same",
            docs_path="/same",
          ),
        ),
      ),
    )
    false
  } catch {
    @core.AppBuildError::DuplicateRoute(..) => true
    _ => false
  }
  assert_true(same_path)

  // Dynamic params, wildcards, query strings, fragments, and whitespace rejected
  for
    bad in [
      "/spec/:id", "/docs/*rest", "/openapi.json?v=1", "/docs#top", "/bad path",
    ] {
    let rej_spec = try {
      ignore(
        @core.App::App().use_bundle(
          @core.OpenApiDocsBundle::OpenApiDocsBundle(
            options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
              info~,
              spec_path=bad,
            ),
          ),
        ),
      )
      false
    } catch {
      @core.AppBuildError::InvalidPattern(..) => true
      _ => false
    }
    assert_true(rej_spec)

    let rej_docs = try {
      ignore(
        @core.App::App().use_bundle(
          @core.OpenApiDocsBundle::OpenApiDocsBundle(
            options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
              info~,
              docs_path=bad,
            ),
          ),
        ),
      )
      false
    } catch {
      @core.AppBuildError::InvalidPattern(..) => true
      _ => false
    }
    assert_true(rej_docs)
  }
}

///|
async test "OpenApiDocsBundle resolves prefixed/mounted spec_url, isolates reused plugin caches, and allows enabled after disabled" {
  let info = @openapi.OpenApiInfo::OpenApiInfo(title="Scoped", version="1.0.0")

  // 1. Prefixed App -> data-url="/api/openapi.json"
  let prefixed_app = @core.App::App(prefix="/api")
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(info~),
      ),
    )
    .get("/ping", ctx => ctx.text_response("pong"))
  let p_docs = prefixed_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/docs",
    ),
  )
  assert_eq(p_docs.status, 200)
  assert_true(
    p_docs.body.read_all_text().contains("data-url=\"/api/openapi.json\""),
  )

  // 1b. Prefixed App with docs_path="/" -> data-url="/api/openapi.json"
  let root_docs_prefixed = @core.App::App(prefix="/api")
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          docs_path="/",
        ),
      ),
    )
    .get("/ping", ctx => ctx.text_response("pong"))
  let p_root_docs = root_docs_prefixed.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/api"),
  )
  assert_eq(p_root_docs.status, 200)
  assert_true(
    p_root_docs.body.read_all_text().contains("data-url=\"/api/openapi.json\""),
  )

  // 2. Mounted sub-app -> data-url="/v1/openapi.json"
  let sub = @core.App::App()
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(info~),
      ),
    )
    .get("/hello", ctx => ctx.text_response("hi"))
  let root = @core.App::App().mount("/v1", sub)
  let m_docs = root.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/v1/docs",
    ),
  )
  assert_eq(m_docs.status, 200)
  assert_true(
    m_docs.body.read_all_text().contains("data-url=\"/v1/openapi.json\""),
  )

  // 3. Reused plugin App must NOT poison spec cache across distinct apps
  let docs_plugin = @core.App::App().use_bundle(
    @core.OpenApiDocsBundle::OpenApiDocsBundle(
      options=@core.OpenApiDocsOptions::OpenApiDocsOptions(info~),
    ),
  )
  let app1 = @core.App::App()
    .use_plugin(docs_plugin)
    .get("/only-one", ctx => ctx.text_response("1"))
  let app2 = @core.App::App()
    .use_plugin(docs_plugin)
    .get("/only-two", ctx => ctx.text_response("2"))
  let spec1 = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  ).body.read_all_text()
  let spec2 = app2.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  ).body.read_all_text()
  assert_true(spec1.contains("/only-one"))
  assert_false(spec1.contains("/only-two"))
  assert_true(spec2.contains("/only-two"))
  assert_false(spec2.contains("/only-one"))

  // 4. Registering enabled=false does not block a later enabled=true bundle
  let reenabled = @core.App::App()
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          enabled=false,
        ),
      ),
    )
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(
          info~,
          enabled=true,
        ),
      ),
    )
    .get("/ok", ctx => ctx.text_response("ok"))
  let re_resp = reenabled.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/openapi.json",
    ),
  )
  assert_eq(re_resp.status, 200)
}
