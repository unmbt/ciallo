///|
async fn remove_tree_best_effort(path : String) -> Unit {
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let kind = @fs.kind(path, follow_symlink=false) catch { _ => return }
  match kind {
    @fs.FileKind::Directory => {
      let entries = @fs.readdir(
        path,
        include_hidden=true,
        include_special=false,
        sort=false,
      ) catch {
        _ => []
      }
      for name in entries {
        remove_tree_best_effort("\{path}/\{name}")
      }
      @fs.remove(path) catch {
        _ => ()
      }
    }
    _ => @fs.remove(path) catch { _ => () }
  }
}

///|
async test "REQ-SSR-07: ESM bytecode packing, deterministic output, C .rodata, and rom_data multi-worker rendering" {
  let entry_js =
    #|import { AsyncLocalStorage } from "node:async_hooks";
    #|import { renderCard } from "./components/card.mjs";
    #|
    #|const als = new AsyncLocalStorage();
    #|
    #|export default {
    #|  async fetch(req) {
    #|    const url = new URL(req.url);
    #|    const user = url.searchParams.get("user") || "anon";
    #|    return als.run({ user }, async () => {
    #|      const html = renderCard(als.getStore().user);
    #|      return new Response(html, {
    #|        status: 200,
    #|        headers: { "content-type": "text/html; charset=utf-8" },
    #|      });
    #|    });
    #|  }
    #|};
  let card_js =
    #|import { shout } from "../utils/text.mjs";
    #|export function renderCard(name) {
    #|  return `<article>${shout(name)}</article>`;
    #|}
  let text_js =
    #|export function shout(s) {
    #|  return s.toUpperCase() + "!";
    #|}

  let map_a : Map[String, String] = Map([
    ("/entry.mjs", entry_js),
    ("/components/card.mjs", card_js),
    ("/utils/text.mjs", text_js),
  ])
  let map_b : Map[String, String] = Map([
    ("utils/text.mjs", text_js),
    ("./components/card.mjs", card_js),
    ("entry.mjs", entry_js),
  ])

  let gen_a = @pack.pack_esm_sources(modules=map_a)
  let gen_b = @pack.pack_esm_sources(modules=map_b)
  assert_eq(gen_a.entry_specifier, "/entry.mjs")
  assert_eq(gen_a.module_count, 3)
  assert_true(gen_a.total_bytecode_bytes > 0L)
  assert_eq(gen_a.c_source, None)
  // Deterministic codegen regardless of map insertion order or leading ./
  assert_eq(gen_a.mbt_source, gen_b.mbt_source)
  assert_true(
    gen_a.mbt_source.contains(
      "pub fn embedded_qjs_bundle() -> @ssr_qjs.EmbeddedQjsBundle",
    ),
  )
  assert_true(gen_a.mbt_source.contains("specifier: \"/components/card.mjs\""))
  assert_true(gen_a.mbt_source.contains("specifier: \"/entry.mjs\""))
  assert_true(gen_a.mbt_source.contains("specifier: \"/utils/text.mjs\""))

  // C .rodata companion generation mode (including mixed-case C prefix)
  let gen_c = @pack.pack_esm_sources(
    modules=map_a,
    options=@pack.EsmPackOptions::EsmPackOptions(
      fn_name="my_bundle",
      c_symbol_prefix="MyAppQjs",
    ),
  )
  assert_true(
    gen_c.mbt_source.contains(
      "extern \"c\" fn my_bundle_c_mod_0_bytes() -> Bytes = \"MyAppQjs_mod_0_bytes\"",
    ),
  )
  let c_src = match gen_c.c_source {
    Some(s) => s
    None => abort("expected c_source when c_symbol_prefix is set")
  }
  assert_true(c_src.contains("static const uint8_t MyAppQjs_mod_0_data["))
  assert_true(
    c_src.contains(
      "MOONBIT_FFI_EXPORT moonbit_bytes_t MyAppQjs_mod_0_bytes(void)",
    ),
  )
  assert_true(c_src.contains("moonbit_make_bytes_raw("))
  assert_true(c_src.contains("static const uint8_t MyAppQjs_mod_2_data["))

  // Multi-worker zero-copy rom_data=true rendering using the packed bundle
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=gen_a.bundle,
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=3, min_idle=3),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())
  assert_eq(engine.pool_stats().idle, 3)

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))
  let users = ["alice", "bob", "carol", "dave", "erin", "frank"]
  let bodies : Array[String] = Array::make(users.length(), "")
  @async.with_task_group(group => {
    for i in 0..<users.length() {
      let idx = i
      let user = users[idx]
      ignore(
        group.spawn(() => {
          let resp = app.fetch(
            @http.Request::Request(
              meth=@http.Method::Get,
              url="/profile?user=\{user}",
            ),
          )
          assert_eq(resp.status, 200)
          bodies[idx] = resp.body.read_all_text()
        }),
      )
    }
  })
  assert_eq(bodies[0], "<article>ALICE!</article>")
  assert_eq(bodies[1], "<article>BOB!</article>")
  assert_eq(bodies[2], "<article>CAROL!</article>")
  assert_eq(bodies[3], "<article>DAVE!</article>")
  assert_eq(bodies[4], "<article>ERIN!</article>")
  assert_eq(bodies[5], "<article>FRANK!</article>")
  assert_eq(engine.pool_stats().in_use, 0)
}

///|
test "REQ-SSR-07: large bytecode linear O(N) assembly, 1-module inline shape, comment sanitization, and empty C guard" {
  let large_bytes = Bytes::make(5000, b'\x42')
  let bundle : @ssr_qjs.EmbeddedQjsBundle = {
    entry_specifier: "/big.mjs",
    modules: [
      { specifier: "/big.mjs", bytecode: large_bytes, },
      { specifier: "/empty.mjs", bytecode: b"", },
      { specifier: "/tricky*/mod.mjs", bytecode: b"\x01\x02", },
    ],
  }
  let pure = @pack.generate_qjs_bundle_code(bundle)
  assert_true(
    pure.mbt_source.contains(
      "let buf : FixedArray[Byte] = FixedArray::make(5000, b'\\x00')",
    ),
  )
  assert_true(pure.mbt_source.contains("let c0 = b\""))
  assert_true(pure.mbt_source.contains("buf.blit_from_bytes(0, c0, 0, 4096)"))
  assert_true(pure.mbt_source.contains("let c1 = b\""))
  assert_true(pure.mbt_source.contains("buf.blit_from_bytes(4096, c1, 0, 904)"))
  assert_true(pure.mbt_source.contains("Bytes::from_array(buf)"))

  let with_c = @pack.generate_qjs_bundle_code(
    bundle,
    options=@pack.EsmPackOptions::EsmPackOptions(c_symbol_prefix="edge_qjs"),
  )
  let c_src = with_c.c_source.unwrap()
  assert_true(c_src.contains("edge_qjs_mod_0_data[5000]"))
  assert_true(c_src.contains("moonbit_make_bytes_raw(5000)"))
  // Module 1 is empty: must NOT emit invalid ISO C zero-length array
  assert_true(!c_src.contains("edge_qjs_mod_1_data[0]"))
  assert_true(c_src.contains("return moonbit_make_bytes(0, 0);"))
  // Module 2 contains `*/`: must be sanitized in C block comment
  assert_true(c_src.contains("/* Module 2: /tricky* /mod.mjs (2 bytes) */"))
  assert_true(!c_src.contains("/* Module 2: /tricky*/"))

  // Single-module bundle uses inline moonfmt array shape when <= 80 chars
  let single = @pack.pack_esm_sources(
    modules=Map([
      ("/a.mjs", "export default { fetch() { return new Response('ok'); } };"),
    ]),
  )
  assert_true(
    single.mbt_source.contains(
      "    modules: [{ specifier: \"/a.mjs\", bytecode: embedded_qjs_bundle_mod_0_bc, }],",
    ),
  )
}

///|
async test "REQ-SSR-07: --assets-only companion .br/.gz pairing, strong ETag, gzip precompression, and StaticBundle serving" {
  let repeated_js = StringBuilder(capacity=1024)
  for i in 0..<40 {
    repeated_js.write_string("console.log('ciallo-asset-line-\{i}');\n")
  }
  let js_bytes = Bytes::from_array(
    repeated_js.to_string().to_array().map(c => c.to_int().to_byte()),
  )
  let html_sb = StringBuilder(capacity=1024)
  html_sb.write_string("<!doctype html><html><body>")
  for _ in 0..<30 {
    html_sb.write_string("<p>Hello Ciallo SSR Static Assets</p>")
  }
  html_sb.write_string("</body></html>")
  let html_bytes = Bytes::from_array(
    html_sb.to_string().to_array().map(c => c.to_int().to_byte()),
  )
  let fake_br = b"\x1b\x04\x00\xf8\x25\x10"
  let prebuilt_css_gz = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"
  let fake_png = Bytes::make(512, b'\x89')
  let standalone_tar_gz = b"\x1f\x8b\x08\x00\x01\x02\x03\x04"

  let files_a : Map[String, Bytes] = Map([
    ("/index.html", html_bytes),
    ("/assets/app.js", js_bytes),
    ("/assets/app.js.br", fake_br),
    ("/assets/style.css", b"body{color:red}"),
    ("/assets/style.css.gz", prebuilt_css_gz),
    ("/assets/logo.png", fake_png),
    ("/downloads/release.tar.gz", standalone_tar_gz),
  ])
  let files_b : Map[String, Bytes] = Map([
    ("downloads/release.tar.gz", standalone_tar_gz),
    ("./assets/logo.png", fake_png),
    ("assets/style.css.gz", prebuilt_css_gz),
    ("assets/style.css", b"body{color:red}"),
    ("assets/app.js.br", fake_br),
    ("assets/app.js", js_bytes),
    ("index.html", html_bytes),
  ])

  let gen_a = @pack.pack_assets_from_map(files=files_a)
  let gen_b = @pack.pack_assets_from_map(files=files_b)
  // Byte-exact deterministic ordering regardless of input order
  assert_eq(gen_a.mbt_source, gen_b.mbt_source)
  // Companion .br and .gz files were paired, not emitted as standalone assets
  assert_eq(gen_a.assets.length(), 5)
  assert_eq(gen_a.summaries[0].path, "/assets/app.js")
  assert_eq(gen_a.summaries[1].path, "/assets/logo.png")
  assert_eq(gen_a.summaries[2].path, "/assets/style.css")
  assert_eq(gen_a.summaries[3].path, "/downloads/release.tar.gz")
  assert_eq(gen_a.summaries[4].path, "/index.html")

  // /assets/app.js: has companion .br AND auto-generated .gz smaller than raw
  assert_eq(gen_a.assets[0].br_bytes, Some(fake_br))
  match gen_a.assets[0].gzip_bytes {
    Some(gz) => {
      assert_true(gz.length() < js_bytes.length())
      assert_eq(@compress_codec.gzip_decompress(gz[:]), js_bytes)
    }
    None => abort("expected auto-gzip for /assets/app.js")
  }
  assert_eq(gen_a.assets[0].etag, @vfs.compute_strong_etag(js_bytes[:]))

  // /assets/logo.png: already compressed -> skipped auto-gzip
  assert_eq(gen_a.assets[1].gzip_bytes, None)
  // /assets/style.css: kept prebuilt companion .gz verbatim
  assert_eq(gen_a.assets[2].gzip_bytes, Some(prebuilt_css_gz))
  // /downloads/release.tar.gz: standalone .gz preserved
  assert_eq(gen_a.assets[3].bytes, standalone_tar_gz)
  // /index.html: auto-gzipped + verified round-trip
  match gen_a.assets[4].gzip_bytes {
    Some(gz) => assert_eq(@compress_codec.gzip_decompress(gz[:]), html_bytes)
    None => abort("expected auto-gzip for /index.html")
  }

  // Verify generated code structure
  assert_true(
    gen_a.mbt_source.contains(
      "pub fn embedded_public_assets() -> @static.MemoryAssetSource",
    ),
  )
  assert_true(gen_a.mbt_source.contains("br_bytes="))
  assert_true(gen_a.mbt_source.contains("gzip_bytes="))

  // Serve directly via MemoryAssetSource + serve_static_request
  let source = @static.MemoryAssetSource::MemoryAssetSource(assets=gen_a.assets)
  let br_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/assets/app.js",
    headers=@http.Headers::Headers(entries=[("accept-encoding", "br, gzip")]),
  )
  let br_resp = @static.serve_static_request(br_req, source).unwrap()
  assert_eq(br_resp.status, 200)
  assert_eq(br_resp.headers.get("content-encoding"), Some("br"))
  let br_etag = br_resp.headers.get("etag").unwrap()
  assert_true(br_etag.has_suffix("-br\""))
  assert_eq(br_resp.body.read_all_bytes(), fake_br)

  // Identity request receives exact base strong ETag
  let id_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/assets/app.js",
  )
  let id_resp = @static.serve_static_request(id_req, source).unwrap()
  assert_eq(id_resp.status, 200)
  assert_eq(id_resp.headers.get("etag"), Some(gen_a.assets[0].etag))

  // Conditional 304 Not Modified using computed strong ETag
  let cond_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/index.html",
    headers=@http.Headers::Headers(entries=[
      ("if-none-match", gen_a.assets[4].etag),
    ]),
  )
  let cond_resp = @static.serve_static_request(cond_req, source).unwrap()
  assert_eq(cond_resp.status, 304)
}

///|
async test "REQ-SSR-07: filesystem round-trip pack_esm_dir + pack_assets_dir + write_or_check_file --check drift detection" {
  let base_dir = "_build/ciallo_qjs_pack_roundtrip_test"
  remove_tree_best_effort(base_dir)
  defer @async.protect_from_cancel(() => remove_tree_best_effort(base_dir))

  let esm_dir = "\{base_dir}/server"
  let pub_dir = "\{base_dir}/public"
  let out_dir = "\{base_dir}/generated"
  @fs.mkdir("\{esm_dir}/lib", recursive=true, allow_existing=true)
  @fs.mkdir("\{pub_dir}/assets", recursive=true, allow_existing=true)
  @fs.mkdir("\{pub_dir}/.well-known", recursive=true, allow_existing=true)

  @fs.write_text(
    "\{esm_dir}/lib/greet.mjs",
    "export function greet(who) { return `Hello, ${who} from packed bytecode!`; }\n",
  )
  @fs.write_text(
    "\{esm_dir}/entry.mjs",
    "import { greet } from './lib/greet.mjs';\nexport default { async fetch(req) { const name = new URL(req.url).searchParams.get('n') || 'Ciallo'; return new Response(greet(name), { headers: { 'content-type': 'text/plain' } }); } };\n",
  )
  @fs.write_text("\{esm_dir}/README.txt", "ignored non-js file\n")

  @fs.write_text(
    "\{pub_dir}/index.html",
    "<!doctype html><html><body>" +
    "<span>ciallo-static-test</span>".repeat(20) +
    "</body></html>",
  )
  @fs.write_text(
    "\{pub_dir}/assets/client.js",
    "export const version = '0.4.0';\n".repeat(20),
  )
  @fs.write_text("\{pub_dir}/assets/client.js.br", "fake-br-payload")
  @fs.write_text(
    "\{pub_dir}/assets/client.js.map",
    "{\"version\":3,\"sources\":[\"secret.ts\"]}",
  )
  @fs.write_text(
    "\{pub_dir}/.well-known/security.txt",
    "Contact: security@ciallo.dev\n",
  )
  @fs.write_text("\{pub_dir}/.env", "SECRET=must_not_be_packed\n")
  @fs.write_text("\{pub_dir}/.env.local", "SECRET2=must_not_be_packed\n")
  @fs.write_text("\{pub_dir}/.ENV.PROD", "SECRET3=must_not_be_packed\n")

  // 1. Pack ESM directory -> write -> --check passes -> render via from_embedded -> drift detected
  let packed_esm = @pack.pack_esm_dir(
    dir=esm_dir,
    options=@pack.EsmPackOptions::EsmPackOptions(c_symbol_prefix="rt_qjs"),
  )
  assert_eq(packed_esm.entry_specifier, "/entry.mjs")
  assert_eq(packed_esm.module_count, 2)
  let esm_mbt_path = "\{out_dir}/qjs_bundle.gen.mbt"
  let esm_c_path = "\{out_dir}/qjs_bundle.gen.c"
  assert_true(
    @pack.write_or_check_file(
      path=esm_mbt_path,
      content=packed_esm.mbt_source,
      check_only=false,
    ),
  )
  assert_true(
    @pack.write_or_check_file(
      path=esm_c_path,
      content=packed_esm.c_source.unwrap(),
      check_only=false,
    ),
  )
  // Idempotent --check passes
  assert_true(
    @pack.write_or_check_file(
      path=esm_mbt_path,
      content=packed_esm.mbt_source,
      check_only=true,
    ),
  )
  assert_true(
    @pack.write_or_check_file(
      path=esm_c_path,
      content=packed_esm.c_source.unwrap(),
      check_only=true,
    ),
  )

  // Render from the packed EmbeddedQjsBundle
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=packed_esm.bundle,
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=2, min_idle=1),
  )
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())
  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?n=Phase5"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "Hello, Phase5 from packed bytecode!")

  // Tamper and verify --check raises DriftDetected
  @fs.write_text(esm_mbt_path, "// tampered\n")
  let drifted = try {
    ignore(
      @pack.write_or_check_file(
        path=esm_mbt_path,
        content=packed_esm.mbt_source,
        check_only=true,
      ),
    )
    false
  } catch {
    @pack.PackError::DriftDetected(..) => true
    _ => false
  }
  assert_true(drifted)

  // Missing file raises DriftDetected
  let missing = try {
    ignore(
      @pack.write_or_check_file(
        path="\{out_dir}/does_not_exist.gen.mbt",
        content="abc",
        check_only=true,
      ),
    )
    false
  } catch {
    @pack.PackError::DriftDetected(..) => true
    _ => false
  }
  assert_true(missing)

  // 2. Pack static assets directory -> write -> --check passes -> tamper drift detected
  let packed_assets = @pack.pack_assets_dir(dir=pub_dir)
  // .well-known/security.txt is included; .env / .env.local are excluded
  assert_eq(packed_assets.assets.length(), 3)
  assert_eq(packed_assets.summaries[0].path, "/.well-known/security.txt")
  assert_eq(packed_assets.summaries[1].path, "/assets/client.js")
  assert_true(packed_assets.summaries[1].br_bytes is Some(_))
  assert_true(packed_assets.summaries[1].gzip_bytes is Some(_))
  assert_eq(packed_assets.summaries[2].path, "/index.html")
  assert_true(packed_assets.summaries[2].gzip_bytes is Some(_))

  let assets_mbt_path = "\{out_dir}/public_assets.gen.mbt"
  assert_true(
    @pack.write_or_check_file(
      path=assets_mbt_path,
      content=packed_assets.mbt_source,
      check_only=false,
    ),
  )
  assert_true(
    @pack.write_or_check_file(
      path=assets_mbt_path,
      content=packed_assets.mbt_source,
      check_only=true,
    ),
  )
}

///|
test "REQ-SSR-07: identifier validation, control-char rejection, last_modified_secs, missing entry, and syntax error diagnostics" {
  let invalid_fns = ["fn", "async", "main", "MyBundle", "_", "bad-name", ""]
  for name in invalid_fns {
    let rejected = try {
      ignore(
        @pack.pack_esm_sources(
          modules=Map([("/entry.mjs", "export default { fetch() {} };")]),
          options=@pack.EsmPackOptions::EsmPackOptions(fn_name=name),
        ),
      )
      false
    } catch {
      @pack.PackError::InvalidArgument(_) => true
      _ => false
    }
    assert_true(rejected)
  }

  let invalid_aliases = ["bad-alias", "UpperAlias", "_", "async", ""]
  for alias_name in invalid_aliases {
    let rejected = try {
      ignore(
        @pack.pack_assets_from_map(
          files=Map([("/a.txt", b"hello")]),
          options=@pack.AssetsPackOptions::AssetsPackOptions(
            static_alias=alias_name,
          ),
        ),
      )
      false
    } catch {
      @pack.PackError::InvalidArgument(_) => true
      _ => false
    }
    assert_true(rejected)
  }

  // Control characters (e.g. newline) in specifier must be rejected
  let ctrl_rejected = try {
    ignore(
      @pack.generate_qjs_bundle_code({
        entry_specifier: "/ok.mjs\nlet evil = 1",
        modules: [{ specifier: "/ok.mjs\nlet evil = 1", bytecode: b"\x01", }],
      }),
    )
    false
  } catch {
    @pack.PackError::InvalidArgument(_) => true
    _ => false
  }
  assert_true(ctrl_rejected)

  // last_modified_secs is preserved by generate_assets_mbt
  let lm_asset = @vfs.EmbeddedAsset::EmbeddedAsset(
    path="/hello.txt",
    bytes=b"hello",
    last_modified_secs=1700000000L,
  )
  let lm_src = @pack.generate_assets_mbt([lm_asset])
  assert_true(lm_src.contains("last_modified_secs=1700000000L,"))

  let missing_entry = try {
    ignore(
      @pack.pack_esm_sources(
        modules=Map([
          ("/a.mjs", "export const x = 1;"),
          ("/b.mjs", "export const y = 2;"),
        ]),
      ),
    )
    false
  } catch {
    @pack.PackError::EntryNotFound(_) => true
    _ => false
  }
  assert_true(missing_entry)

  let syntax_err_spec = try {
    ignore(
      @pack.pack_esm_sources(
        modules=Map([
          (
            "/entry.mjs", "import './broken.mjs'; export default { fetch() {} };",
          ),
          ("/broken.mjs", "export function bad( {"),
        ]),
      ),
    )
    ""
  } catch {
    @pack.PackError::CompileFailed(specifier~, ..) => specifier
    _ => ""
  }
  assert_eq(syntax_err_spec, "/broken.mjs")

  let empty_assets_src = @pack.generate_assets_mbt([])
  assert_true(
    empty_assets_src.contains(
      "@static.MemoryAssetSource::MemoryAssetSource(assets=[])",
    ),
  )
}
