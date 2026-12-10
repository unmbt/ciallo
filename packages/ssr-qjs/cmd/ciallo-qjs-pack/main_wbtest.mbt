///|
test "ciallo-qjs-pack CLI arg parsing via unmbt/cac: help, version, ESM, C rodata, and --assets-only" {
  match parse_cli_args(argv=[]) {
    Ok(CliAction::PrintText(txt)) => {
      assert_true(txt.contains("ciallo-qjs-pack"))
      assert_true(txt.contains("--assets-only"))
    }
    _ => abort("expected help text for empty argv")
  }
  match parse_cli_args(argv=["--help"]) {
    Ok(CliAction::PrintText(txt)) =>
      assert_true(txt.contains("ciallo-qjs-pack"))
    _ => abort("expected help text for --help")
  }
  match parse_cli_args(argv=["--version"]) {
    Ok(CliAction::PrintText(txt)) => assert_true(txt.contains("0.4.0"))
    _ => abort("expected version text for --version")
  }

  match
    parse_cli_args(argv=[
      "--dir", "dist/server", "-o", "gen/bundle.mbt", "--entry", "/index.mjs", "--c-out",
      "gen/bundle.c", "--c-prefix", "MyAppQjs", "--fn", "my_bundle", "--qjs-alias",
      "qjs", "--check",
    ]) {
    Ok(
      CliAction::PackEsm(
        dir="dist/server",
        out_path="gen/bundle.mbt",
        c_out_path=Some("gen/bundle.c"),
        options~,
        check_only=true,
      ),
    ) => {
      assert_eq(options.entry_specifier, Some("/index.mjs"))
      assert_eq(options.fn_name, "my_bundle")
      assert_eq(options.qjs_alias, "qjs")
      assert_eq(options.c_symbol_prefix, Some("MyAppQjs"))
    }
    _ => abort("expected PackEsm action")
  }

  match
    parse_cli_args(argv=[
      "--assets-only", "--dir=public", "--out=gen/assets.mbt", "--static-alias",
      "vfs", "--min-gzip-bytes=512", "--no-gzip",
    ]) {
    Ok(
      CliAction::PackAssets(
        dir="public",
        out_path="gen/assets.mbt",
        options~,
        check_only=false,
      ),
    ) => {
      assert_eq(options.fn_name, "embedded_public_assets")
      assert_eq(options.static_alias, "vfs")
      assert_eq(options.min_gzip_bytes, 512)
      assert_eq(options.precompress_gzip, false)
    }
    _ => abort("expected PackAssets action")
  }
}

///|
test "ciallo-qjs-pack CLI arg parsing via unmbt/cac rejects invalid and conflicting flags" {
  // Missing required flags
  assert_true(parse_cli_args(argv=["--dir", "a"]) is Err(_))
  // --out == --c-out collision (including separator normalization)
  assert_true(
    parse_cli_args(argv=[
      "--dir", "a", "--out", "gen/same.mbt", "--c-out", "./gen\\same.mbt",
    ])
    is Err(_),
  )
  // Empty --c-out
  assert_true(
    parse_cli_args(argv=["--dir", "a", "--out", "gen/a.mbt", "--c-out", ""])
    is Err(_),
  )
  // --c-prefix without --c-out
  assert_true(
    parse_cli_args(argv=[
      "--dir", "a", "--out", "gen/a.mbt", "--c-prefix", "foo",
    ])
    is Err(_),
  )
  // Mutually exclusive flags in --assets-only
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--c-out", "a.c",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--entry", "/index.mjs",
    ])
    is Err(_),
  )
  // Mutually exclusive flags in ESM mode
  assert_true(
    parse_cli_args(argv=["--dir", "s", "--out", "a.mbt", "--no-gzip"]) is Err(_),
  )
  // Negative --min-gzip-bytes (both space-separated and =)
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--min-gzip-bytes", "-1",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--min-gzip-bytes=-1",
    ])
    is Err(_),
  )
  // Unknown flag and unexpected positional arg
  assert_true(
    parse_cli_args(argv=["--dir", "s", "--out", "a.mbt", "--bogus"]) is Err(_),
  )
  assert_true(
    parse_cli_args(argv=["extra-arg", "--dir", "s", "--out", "a.mbt"]) is Err(_),
  )
}

///|
test "ciallo-qjs-pack combined mode arg parsing and conflict validation" {
  match
    parse_cli_args(argv=[
      "--server-dir", "dist/server", "--client-dir", "dist/client", "--out-dir",
      "cmd/server-native/", "--c-prefix", "my_app", "--entry", "/index.js", "--server-fn",
      "app_ssr_bundle", "--assets-fn", "app_public_assets", "--qjs-alias", "qjs",
      "--static-alias", "st", "--min-gzip-bytes", "128", "--no-gzip", "--check",
    ]) {
    Ok(
      CliAction::PackCombined(
        server_dir="dist/server",
        client_dir="dist/client",
        esm_out_path="cmd/server-native/qjs_bundle.gen.mbt",
        c_out_path="cmd/server-native/qjs_bundle.gen.c",
        assets_out_path="cmd/server-native/assets.gen.mbt",
        esm_options~,
        assets_options~,
        check_only=true,
      ),
    ) => {
      assert_eq(esm_options.entry_specifier, Some("/index.js"))
      assert_eq(esm_options.fn_name, "app_ssr_bundle")
      assert_eq(esm_options.qjs_alias, "qjs")
      assert_eq(esm_options.c_symbol_prefix, Some("my_app"))
      assert_eq(assets_options.fn_name, "app_public_assets")
      assert_eq(assets_options.static_alias, "st")
      assert_eq(assets_options.min_gzip_bytes, 128)
      assert_eq(assets_options.precompress_gzip, false)
    }
    _ => abort("expected PackCombined action")
  }

  // Missing required combined flags
  assert_true(
    parse_cli_args(argv=["--server-dir", "s", "--client-dir", "c"]) is Err(_),
  )
  assert_true(
    parse_cli_args(argv=["--server-dir", "s", "--out-dir", "o"]) is Err(_),
  )
  // Mixing combined flags with legacy single-mode flags
  assert_true(
    parse_cli_args(argv=[
      "--server-dir", "s", "--client-dir", "c", "--out-dir", "o", "--dir", "x",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--server-dir", "s", "--client-dir", "c", "--out-dir", "o", "--assets-only",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--server-dir", "s", "--client-dir", "c", "--out-dir", "o", "--fn", "foo",
    ])
    is Err(_),
  )
  // Combined-only fn flags rejected in single mode
  assert_true(
    parse_cli_args(argv=["--dir", "s", "--out", "a.mbt", "--server-fn", "foo"])
    is Err(_),
  )
  // Colliding --server-fn / --assets-fn and empty --c-prefix rejected
  assert_true(
    parse_cli_args(argv=[
      "--server-dir", "s", "--client-dir", "c", "--out-dir", "o", "--server-fn",
      "same_fn", "--assets-fn", "same_fn",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--server-dir", "s", "--client-dir", "c", "--out-dir", "o", "--c-prefix", "",
    ])
    is Err(_),
  )
}

///|
async test "ciallo-qjs-pack combined mode generates 3 files and verifies --check idempotency and drift" {
  let root = "_build/tmp_ciallo_qjs_pack_combined_wbtest"
  let server_dir = "\{root}/dist/server"
  let client_dir = "\{root}/dist/client"
  let out_dir = "\{root}/gen"
  @fs.remove(root, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  defer @async.protect_from_cancel(() => {
    @fs.remove(root, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })
  @fs.mkdir(server_dir, permission=0o755, recursive=true, allow_existing=true)
  @fs.mkdir(
    "\{client_dir}/assets",
    permission=0o755,
    recursive=true,
    allow_existing=true,
  )
  @fs.write_text(
    "\{server_dir}/entry.mjs",
    "export default { async fetch() { return new Response('ok'); } };\n",
  )
  @fs.write_text("\{client_dir}/assets/app.js", "console.log('hi');\n")

  // Pack all 3 files in a single command
  let gen_action = match
    parse_cli_args(argv=[
      "--server-dir", server_dir, "--client-dir", client_dir, "--out-dir", out_dir,
      "--c-prefix", "wb_test_qjs",
    ]) {
    Ok(a) => a
    Err(e) => abort("parse failed: \{e}")
  }
  match execute_cli_action(gen_action) {
    Ok(lines) => assert_eq(lines.length(), 3)
    Err(e) => abort("execute failed: \{e}")
  }

  assert_true(@fs.exists("\{out_dir}/qjs_bundle.gen.mbt"))
  assert_true(@fs.exists("\{out_dir}/qjs_bundle.gen.c"))
  assert_true(@fs.exists("\{out_dir}/assets.gen.mbt"))

  // --check passes across all 3 files
  let check_action = match
    parse_cli_args(argv=[
      "--server-dir", server_dir, "--client-dir", client_dir, "--out-dir", out_dir,
      "--c-prefix", "wb_test_qjs", "--check",
    ]) {
    Ok(a) => a
    Err(e) => abort("parse failed: \{e}")
  }
  match execute_cli_action(check_action) {
    Ok(lines) => assert_eq(lines.length(), 3)
    Err(e) => abort("expected --check to pass: \{e}")
  }

  // Tamper with assets.gen.mbt -> --check fails with drift
  @fs.write_text("\{out_dir}/assets.gen.mbt", "// drifted\n")
  assert_true(execute_cli_action(check_action) is Err(_))

  // Regenerate, then tamper with qjs_bundle.gen.c -> --check fails with drift
  assert_true(execute_cli_action(gen_action) is Ok(_))
  @fs.write_text("\{out_dir}/qjs_bundle.gen.c", "/* drifted */\n")
  assert_true(execute_cli_action(check_action) is Err(_))
}
