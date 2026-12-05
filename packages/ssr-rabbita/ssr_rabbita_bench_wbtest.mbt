///|
#derive(ToJson)
struct BenchPageProps {
  title : String
  items : Array[String]
}

///|
fn bench_page_view(props : BenchPageProps) -> @html.Html {
  @html.main_(class="container", [
    @html.h1(props.title),
    @html.ul(props.items.map(item => @html.li(item))),
  ])
}

///|
test "bench rabbita page render_page_html" (b : @bench.T) {
  let props : BenchPageProps = {
    title: "Ciallo + Rabbita Native SSR",
    items: [
      "Zero QuickJS overhead", "Cross-target native/js/wasm", "HTML-safe JSON hydration </script>",
      "SingleFlight + SWR ready", "Typed async loaders",
    ],
  }
  let doc = RabbitaDocumentOptions::RabbitaDocumentOptions(
    lang="en",
    title="Ciallo Bench",
    stylesheets=["/_rabbita/app.css"],
    scripts=[
      @html.script(src="/_rabbita/app.js", type_="module", @html.nothing),
    ],
  )
  b.bench(name="rabbita::render_page_html", () => {
    b.keep(render_page_html(props, bench_page_view, document=doc))
  })
}

///|
test "bench escape_html_json xss" (b : @bench.T) {
  let raw = "{\"title\":\"Hello </script><script>alert(1)</script>\",\"desc\":\"a & b \u{2028} ok\"}"
  b.bench(name="rabbita::escape_html_json/xss", () => {
    b.keep(escape_html_json(raw))
  })
}

///|
test "bench escape_html_json clean" (b : @bench.T) {
  let raw = "{\"title\":\"Hello World\",\"count\":42,\"tags\":[\"ssr\",\"rabbita\"]}"
  b.bench(name="rabbita::escape_html_json/clean", () => {
    b.keep(escape_html_json(raw))
  })
}
