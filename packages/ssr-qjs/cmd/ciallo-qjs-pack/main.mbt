///|
priv enum CliAction {
  PrintText(String)
  PackEsm(
    dir~ : String,
    out_path~ : String,
    c_out_path~ : String?,
    options~ : @pack.EsmPackOptions,
    check_only~ : Bool,
  )
  PackAssets(
    dir~ : String,
    out_path~ : String,
    options~ : @pack.AssetsPackOptions,
    check_only~ : Bool,
  )
  PackCombined(
    server_dir~ : String,
    client_dir~ : String,
    esm_out_path~ : String,
    c_out_path~ : String,
    assets_out_path~ : String,
    esm_options~ : @pack.EsmPackOptions,
    assets_options~ : @pack.AssetsPackOptions,
    check_only~ : Bool,
  )
}

///|
fn build_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-qjs-pack")
  cli
  .command(
    "",
    description="Compile ESM modules to rom_data=true QuickJS bytecode or pack precompressed static assets (single or combined server+client mode)",
  )
  .usage("[options]")
  .option(
    "--dir <dir>",
    "Input directory (.mjs/.js ESM dir or static assets dir)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <file>",
    "Output MoonBit .mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--server-dir <dir>",
    "Combined mode: ESM server directory (outputs qjs_bundle.gen.mbt + qjs_bundle.gen.c)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--client-dir <dir>",
    "Combined mode: static client assets directory (outputs assets.gen.mbt)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--out-dir <dir>",
    "Combined mode: output directory for qjs_bundle.gen.{mbt,c} and assets.gen.mbt",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--entry <specifier>",
    "Entry module specifier (e.g. /entry.mjs; auto-detected if omitted)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--c-out <file>",
    "Optional companion C .rodata bytecode file (static const uint8_t[])",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--c-prefix <prefix>",
    "C symbol prefix for --c-out or combined mode (default: ciallo_qjs_pack)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--fn <name>",
    "Generated MoonBit function name (single mode)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--server-fn <name>",
    "Generated MoonBit function name for qjs_bundle.gen.mbt in combined mode (default: embedded_qjs_bundle)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--assets-fn <name>",
    "Generated MoonBit function name for assets.gen.mbt in combined mode (default: embedded_public_assets)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--qjs-alias <alias>",
    "Package alias for unmbt/ciallo-ssr-qjs (default: ssr_qjs)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--assets-only", "Generate cross-target MemoryAssetSource .mbt from static directory",
  )
  .option(
    "--static-alias <alias>",
    "Package alias for unmbt/ciallo-static (default: static)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--min-gzip-bytes <n>",
    "Minimum raw size for automatic gzip precompression (default: 256)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--no-gzip",
    "Disable automatic gzip precompression (still attaches existing .br/.gz)",
    negate=false,
  )
  .option(
    "--check", "Verify generated output matches disk without modifying files",
  )
  .example("ciallo-qjs-pack --dir .output/server --out src/qjs_bundle.gen.mbt")
  .example(
    "ciallo-qjs-pack --dir .output/server --out src/qjs_bundle.gen.mbt --c-out src/qjs_bundle.gen.c --c-prefix app_qjs",
  )
  .example(
    "ciallo-qjs-pack --assets-only --dir dist/client --out src/public_assets.gen.mbt --check",
  )
  .example(
    "ciallo-qjs-pack --server-dir dist/server --client-dir dist/client --out-dir cmd/server-native --c-prefix app_qjs --check",
  )
  |> ignore
  cli.help().version("0.5.0", custom_flags="-V, --version") |> ignore
  cli
}

///|
fn normalize_cli_path(raw : String) -> String {
  let sb = StringBuilder(capacity=raw.length())
  for ch in raw {
    if ch == '\\' {
      sb.write_char('/')
    } else {
      sb.write_char(ch)
    }
  }
  let mut out = sb.to_string()
  while out.has_prefix("./") {
    out = out[2:].to_owned()
  }
  while out.length() > 1 && out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
fn join_out_dir_file(out_dir : String, file_name : String) -> String {
  let sb = StringBuilder(capacity=out_dir.length())
  for ch in out_dir {
    if ch == '\\' {
      sb.write_char('/')
    } else {
      sb.write_char(ch)
    }
  }
  let mut clean = sb.to_string()
  while clean.length() > 1 && clean.has_suffix("/") {
    clean = clean[:clean.length() - 1].to_owned()
  }
  if clean == "/" {
    "/\{file_name}"
  } else {
    "\{clean}/\{file_name}"
  }
}

///|
fn parse_cli_args(argv? : Array[String]) -> Result[CliAction, String] {
  let cli = build_cli()
  let outcome = cli.parse(argv?, run=false) catch {
    err => return Err("ciallo-qjs-pack: \{err}")
  }
  match outcome {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      return Ok(CliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) => {
      if cli.raw_args().is_empty() {
        return Ok(CliAction::PrintText(cli.render_help()))
      }
      let dir_opt = ctx.string("dir")
      let out_opt = ctx.string("out")
      let server_dir_opt = ctx.string("serverDir")
      let client_dir_opt = ctx.string("clientDir")
      let out_dir_opt = ctx.string("outDir")
      let assets_only = ctx.bool("assetsOnly")
      let check_only = ctx.bool("check")
      let no_gzip_flag = ctx.has("noGzip") && ctx.bool("noGzip")
      let entry_opt = ctx.string("entry")
      let c_out_opt = ctx.string("cOut")
      let c_prefix_opt = ctx.string("cPrefix")
      let fn_name_opt = ctx.string("fn")
      let server_fn_opt = ctx.string("serverFn")
      let assets_fn_opt = ctx.string("assetsFn")
      let qjs_alias_opt = ctx.string("qjsAlias")
      let static_alias_opt = ctx.string("staticAlias")
      let min_gzip_bytes_opt : Int32? = match ctx.string("minGzipBytes") {
        Some(raw) => {
          let parsed = @string.parse_int(raw) catch {
            _ =>
              return Err(
                "ciallo-qjs-pack: invalid --min-gzip-bytes value '\{raw}'",
              )
          }
          if parsed < 0 {
            return Err("ciallo-qjs-pack: --min-gzip-bytes must be >= 0")
          }
          Some(parsed)
        }
        None => None
      }

      let has_combined = server_dir_opt is Some(_) ||
        client_dir_opt is Some(_) ||
        out_dir_opt is Some(_)
      if has_combined {
        if dir_opt is Some(_) ||
          out_opt is Some(_) ||
          c_out_opt is Some(_) ||
          assets_only ||
          fn_name_opt is Some(_) {
          return Err(
            "ciallo-qjs-pack: combined mode (--server-dir/--client-dir/--out-dir) cannot be mixed with --dir, --out, --c-out, --assets-only, or --fn (use --server-fn / --assets-fn instead)",
          )
        }
        let server_dir = server_dir_opt.unwrap_or("")
        let client_dir = client_dir_opt.unwrap_or("")
        let out_dir = out_dir_opt.unwrap_or("")
        if server_dir.is_empty() || client_dir.is_empty() || out_dir.is_empty() {
          return Err(
            "ciallo-qjs-pack combined mode requires --server-dir <dir>, --client-dir <dir>, and --out-dir <dir>",
          )
        }
        let server_fn = server_fn_opt.unwrap_or("embedded_qjs_bundle")
        let assets_fn = assets_fn_opt.unwrap_or("embedded_public_assets")
        if server_fn == assets_fn {
          return Err(
            "ciallo-qjs-pack: --server-fn and --assets-fn must differ ('\{server_fn}') in combined mode",
          )
        }
        let qjs_alias = qjs_alias_opt.unwrap_or("ssr_qjs")
        let static_alias = static_alias_opt.unwrap_or("static")
        let c_prefix = c_prefix_opt.unwrap_or("ciallo_qjs_pack")
        if c_prefix.is_empty() {
          return Err("ciallo-qjs-pack: --c-prefix must not be empty")
        }
        let min_gzip_bytes = min_gzip_bytes_opt.unwrap_or(256)
        let esm_options = @pack.EsmPackOptions::EsmPackOptions(
          entry_specifier?=entry_opt,
          fn_name=server_fn,
          qjs_alias~,
          c_symbol_prefix=c_prefix,
        )
        let assets_options = @pack.AssetsPackOptions::AssetsPackOptions(
          fn_name=assets_fn,
          static_alias~,
          precompress_gzip=!no_gzip_flag,
          min_gzip_bytes~,
        )
        return Ok(
          CliAction::PackCombined(
            server_dir~,
            client_dir~,
            esm_out_path=join_out_dir_file(out_dir, "qjs_bundle.gen.mbt"),
            c_out_path=join_out_dir_file(out_dir, "qjs_bundle.gen.c"),
            assets_out_path=join_out_dir_file(out_dir, "assets.gen.mbt"),
            esm_options~,
            assets_options~,
            check_only~,
          ),
        )
      }

      if server_fn_opt is Some(_) || assets_fn_opt is Some(_) {
        return Err(
          "ciallo-qjs-pack: --server-fn and --assets-fn require combined mode (--server-dir, --client-dir, --out-dir)",
        )
      }

      let dir = dir_opt.unwrap_or("")
      let out_path = out_opt.unwrap_or("")
      if dir.is_empty() || out_path.is_empty() {
        return Err(
          "ciallo-qjs-pack requires --dir <dir> and --out <file.mbt> (or combined --server-dir/--client-dir/--out-dir)",
        )
      }

      if assets_only {
        if c_out_opt is Some(_) ||
          c_prefix_opt is Some(_) ||
          entry_opt is Some(_) ||
          qjs_alias_opt is Some(_) {
          return Err(
            "ciallo-qjs-pack: --entry, --c-out, --c-prefix, and --qjs-alias are not supported with --assets-only",
          )
        }
        let fn_name = match fn_name_opt {
          Some(n) => n
          None => "embedded_public_assets"
        }
        let static_alias = match static_alias_opt {
          Some(a) => a
          None => "static"
        }
        let min_gzip_bytes = match min_gzip_bytes_opt {
          Some(n) => n
          None => 256
        }
        let options = @pack.AssetsPackOptions::AssetsPackOptions(
          fn_name~,
          static_alias~,
          precompress_gzip=!no_gzip_flag,
          min_gzip_bytes~,
        )
        return Ok(CliAction::PackAssets(dir~, out_path~, options~, check_only~))
      }

      if static_alias_opt is Some(_) ||
        no_gzip_flag ||
        min_gzip_bytes_opt is Some(_) {
        return Err(
          "ciallo-qjs-pack: --static-alias, --no-gzip, and --min-gzip-bytes require --assets-only",
        )
      }
      if c_prefix_opt is Some(_) && c_out_opt is None {
        return Err("ciallo-qjs-pack: --c-prefix requires --c-out <file.c>")
      }
      match c_out_opt {
        Some(c_path) => {
          if c_path.is_empty() {
            return Err("ciallo-qjs-pack: --c-out must not be empty")
          }
          if normalize_cli_path(c_path) == normalize_cli_path(out_path) {
            return Err(
              "ciallo-qjs-pack: --c-out path must differ from --out path ('\{out_path}')",
            )
          }
        }
        None => ()
      }
      let fn_name = match fn_name_opt {
        Some(n) => n
        None => "embedded_qjs_bundle"
      }
      let qjs_alias = match qjs_alias_opt {
        Some(a) => a
        None => "ssr_qjs"
      }
      let c_symbol_prefix : String? = match c_out_opt {
        Some(_) =>
          Some(
            match c_prefix_opt {
              Some(p) => p
              None => "ciallo_qjs_pack"
            },
          )
        None => None
      }
      let options = @pack.EsmPackOptions::EsmPackOptions(
        entry_specifier?=entry_opt,
        fn_name~,
        qjs_alias~,
        c_symbol_prefix?,
      )
      Ok(
        CliAction::PackEsm(
          dir~,
          out_path~,
          c_out_path=c_out_opt,
          options~,
          check_only~,
        ),
      )
    }
  }
}

///|
async fn execute_cli_action(
  action : CliAction,
) -> Result[Array[String], String] {
  let logs : Array[String] = []
  match action {
    PrintText(text) => logs.push(text)
    PackAssets(dir~, out_path~, options~, check_only~) => {
      let generated = @pack.pack_assets_dir(dir~, options~) catch {
        err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      ignore(
        @pack.write_or_check_file(
          path=out_path,
          content=generated.mbt_source,
          check_only~,
        ) catch {
          err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      if check_only {
        logs.push(
          "ciallo-qjs-pack: up-to-date \{out_path} (\{generated.assets.length()} asset(s))",
        )
      } else {
        logs.push(
          "ciallo-qjs-pack: wrote \{out_path} (\{generated.assets.length()} asset(s))",
        )
      }
    }
    PackEsm(dir~, out_path~, c_out_path~, options~, check_only~) => {
      let generated = @pack.pack_esm_dir(dir~, options~) catch {
        err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      ignore(
        @pack.write_or_check_file(
          path=out_path,
          content=generated.mbt_source,
          check_only~,
        ) catch {
          err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      match (c_out_path, generated.c_source) {
        (Some(c_path), Some(c_src)) => {
          ignore(
            @pack.write_or_check_file(path=c_path, content=c_src, check_only~) catch {
              err =>
                return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
            },
          )
          if check_only {
            logs.push("ciallo-qjs-pack: up-to-date \{c_path}")
          } else {
            logs.push("ciallo-qjs-pack: wrote \{c_path}")
          }
        }
        _ => ()
      }
      if check_only {
        logs.push(
          "ciallo-qjs-pack: up-to-date \{out_path} (entry=\{generated.entry_specifier}, modules=\{generated.module_count}, bytecode=\{generated.total_bytecode_bytes}B)",
        )
      } else {
        logs.push(
          "ciallo-qjs-pack: wrote \{out_path} (entry=\{generated.entry_specifier}, modules=\{generated.module_count}, bytecode=\{generated.total_bytecode_bytes}B)",
        )
      }
    }
    PackCombined(
      server_dir~,
      client_dir~,
      esm_out_path~,
      c_out_path~,
      assets_out_path~,
      esm_options~,
      assets_options~,
      check_only~,
    ) => {
      let generated_esm = @pack.pack_esm_dir(
        dir=server_dir,
        options=esm_options,
      ) catch {
        err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      let generated_assets = @pack.pack_assets_dir(
        dir=client_dir,
        options=assets_options,
      ) catch {
        err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      let c_src = match generated_esm.c_source {
        Some(src) => src
        None =>
          return Err(
            "ciallo-qjs-pack error: combined mode expected C .rodata source to be generated",
          )
      }
      ignore(
        @pack.write_or_check_file(
          path=esm_out_path,
          content=generated_esm.mbt_source,
          check_only~,
        ) catch {
          err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      ignore(
        @pack.write_or_check_file(path=c_out_path, content=c_src, check_only~) catch {
          err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      ignore(
        @pack.write_or_check_file(
          path=assets_out_path,
          content=generated_assets.mbt_source,
          check_only~,
        ) catch {
          err => return Err("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      let verb = if check_only { "up-to-date" } else { "wrote" }
      logs.push(
        "ciallo-qjs-pack: \{verb} \{esm_out_path} (entry=\{generated_esm.entry_specifier}, modules=\{generated_esm.module_count}, bytecode=\{generated_esm.total_bytecode_bytes}B)",
      )
      logs.push("ciallo-qjs-pack: \{verb} \{c_out_path}")
      logs.push(
        "ciallo-qjs-pack: \{verb} \{assets_out_path} (\{generated_assets.assets.length()} asset(s))",
      )
    }
  }
  Ok(logs)
}

///|
async fn[T] cli_fail(msg : String) -> T {
  @stdio.stderr.write(@utf8.encode("error: \{msg}\n")) catch {
    _ => println("error: \{msg}")
  }
  @env.exit(1)
}

///|
async fn main {
  @async.pause()
  let action = match parse_cli_args() {
    Ok(a) => a
    Err(msg) => cli_fail(msg)
  }
  match execute_cli_action(action) {
    Ok(lines) =>
      for line in lines {
        println(line)
      }
    Err(msg) => cli_fail(msg)
  }
}
