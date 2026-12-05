///|
#derive(ToJson)
struct HomePageProps {
  heading : String
  articles : Array[ArticleDto]
}

///|
#derive(ToJson)
struct AboutPageProps {
  stack : String
  note : String
}

///|
fn home_page_view(props : HomePageProps) -> @html.Html {
  @html.main_(class="container", [
    @html.header([
      @html.h1(props.heading),
      @html.p("Pure MoonBit Rabbita SSR across Native, JS, and WASI P2"),
    ]),
    @html.section(
      props.articles.map(article => {
        @html.article([
          @html.h2(article.title),
          @html.p(article.summary),
          @html.span(class="badge", "id=#\{article.id}"),
        ])
      }),
    ),
  ])
}

///|
fn about_page_view(props : AboutPageProps) -> @html.Html {
  @html.main_(class="container", [
    @html.h1("About Ciallo + Rabbita"),
    @html.p(props.stack),
    @html.p(props.note),
  ])
}

///|
fn build_api_plugin(
  store : Ref[Array[ArticleDto]],
) -> @ciallo.App raise @ciallo.AppBuildError {
  let api = @ciallo.App::App()
  ignore(
    api.get_typed(
      "/api/articles",
      _ctx => { items: store.val.copy(), },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listArticles",
        summary="List articles",
      ),
    ),
  )
  ignore(
    api.post_typed(
      "/api/articles",
      (ctx, body : CreateArticleReq) => {
        let next_id = store.val.length() + 1
        let item : ArticleDto = {
          id: next_id,
          title: body.title,
          summary: body.summary,
        }
        store.val.push(item)
        ctx.status(201)
        item
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="createArticle",
        summary="Create an article",
      ),
    ),
  )
  api
}

///|
/// Builds the cross-target (`native` / `js` / `wasm`, zero `#cfg`, zero QuickJS)
/// full-stack Rabbita + Ciallo application sharing `#ciallo.schema` API contracts,
/// precompressed static assets, SWR caching, and HTML-safe JSON hydration.
pub fn build_fullstack_app(
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
  render_counter? : Ref[Int32],
) -> @ciallo.App raise @ciallo.AppBuildError {
  let store : Ref[Array[ArticleDto]] = {
    val: [
      {
        id: 1,
        title: "Zero-QuickJS Rabbita SSR",
        summary: "Compiled directly to native machine code, JS ESM, and Wasm.",
      },
      {
        id: 2,
        title: "HTML-Safe Hydration </script>",
        summary: "Escapes <, >, &, U+2028, and U+2029 inside JSON state scripts.",
      },
    ],
  }
  let doc = @ssr_rabbita.RabbitaDocumentOptions::RabbitaDocumentOptions(
    lang="en",
    title="Ciallo + Rabbita Fullstack",
    stylesheets=["/_rabbita/app.css"],
    scripts=[
      @html.script(src="/_rabbita/client.js", type_="module", @html.nothing),
    ],
  )
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine(document=doc)
    .route(
      pathname="/",
      title="Ciallo + Rabbita Home",
      loader=(_req, _params, ssr_ctx) => {
        match render_counter {
          Some(c) => c.val = c.val + 1
          None => ()
        }
        let resp = (ssr_ctx.loopback_fetch)(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="http://ciallo.internal/api/articles",
          ),
        ) catch {
          _ => return { heading: "Ciallo + Rabbita", articles: [], }
        }
        let text = resp.body.read_all_text() catch { _ => "{\"items\":[]}" }
        let parsed : ArticleListResp = @json.from_json(@json.parse(text)) catch {
          _ => { items: [], }
        }
        { heading: "Ciallo + Rabbita", articles: parsed.items, }
      },
      view=home_page_view,
    )
    .route(
      pathname="/about",
      title="About Ciallo + Rabbita",
      loader=(_req, _params, _ssr_ctx) => {
        match render_counter {
          Some(c) => c.val = c.val + 1
          None => ()
        }
        {
          stack: "unmbt/ciallo + unmbt/ciallo-ssr-rabbita",
          note: "Prerendered static HTML with zero JS runtime dependency.",
        }
      },
      view=about_page_view,
    )

  // Lexical hook order rule: mount global cross-cutting bundles FIRST, then API plugin, then SsrBundle LAST.
  @ciallo.App::App()
  .use_bundle(@compress.CompressBundle::CompressBundle())
  .use_plugin(build_api_plugin(store))
  .use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      assets=embedded_public_assets(),
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::prerender("/about"),
        @ssr.SsrRouteRule::swr(
          "/",
          ttl_secs=60,
          stale_while_revalidate_secs=300,
        ),
      ]),
    ),
  )
}
