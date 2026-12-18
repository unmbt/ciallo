///|
extern "js" fn js_read_process_env_pairs() -> FixedArray[String] =
  #| () => {
  #|   const out = [];
  #|   if (
  #|     typeof globalThis.Deno !== "undefined" &&
  #|     globalThis.Deno &&
  #|     globalThis.Deno.env &&
  #|     typeof globalThis.Deno.env.toObject === "function"
  #|   ) {
  #|     try {
  #|       for (const [k, v] of Object.entries(globalThis.Deno.env.toObject())) {
  #|         if (typeof v === "string") {
  #|           out.push(k, v);
  #|         }
  #|       }
  #|       return out;
  #|     } catch (_) {
  #|       return out;
  #|     }
  #|   }
  #|   if (typeof process !== "undefined" && process && process.env) {
  #|     for (const [k, v] of Object.entries(process.env)) {
  #|       if (typeof v === "string") {
  #|         out.push(k, v);
  #|       }
  #|     }
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn js_read_optional_text_file(
  path : String,
) -> @js_async.Promise[FixedArray[String]] =
  #| async (path) => {
  #|   let fsMod;
  #|   try {
  #|     fsMod = await import("node:fs/promises");
  #|   } catch (_) {
  #|     return ["unavailable", ""];
  #|   }
  #|   const fs = fsMod.default || fsMod;
  #|   if (!fs || typeof fs.readFile !== "function") {
  #|     return ["unavailable", ""];
  #|   }
  #|   try {
  #|     const text = await fs.readFile(path, "utf8");
  #|     return ["ok", text];
  #|   } catch (err) {
  #|     if (err && (err.code === "ENOENT" || err.code === "ENOTDIR")) {
  #|       return ["missing", ""];
  #|     }
  #|     const msg = err && err.message ? String(err.message) : String(err);
  #|     return ["error", msg];
  #|   }
  #| }

///|
/// Reads all string environment variables from the active JS runtime (`process.env` on
/// Node.js/Bun, `Deno.env.toObject()` on Deno). Returns an empty map on edge runtimes
/// such as Cloudflare Workers where environment bindings arrive via `JsEnv`.
pub fn read_process_env() -> Map[String, String] {
  let flat = js_read_process_env_pairs()
  let out : Map[String, String] = Map([])
  let mut i = 0
  while i + 1 < flat.length() {
    out[flat[i]] = flat[i + 1]
    i = i + 2
  }
  out
}

///|
/// Reads a UTF-8 text file at `path` using a dynamic `import("node:fs/promises")` so
/// Cloudflare Workers bundles are not polluted with static `node:*` imports.
/// Returns `None` when the file does not exist (`ENOENT`/`ENOTDIR`), raises
/// `@runtime.RuntimeError::Unavailable` when the host runtime exposes no filesystem API,
/// and raises `@runtime.RuntimeError::IoFailure` on other I/O errors (e.g., directory/permission).
pub async fn read_optional_text_file(
  path : StringView,
) -> String? raise @runtime.RuntimeError {
  let path_str = path.to_owned()
  let res = js_read_optional_text_file(path_str).wait() catch {
    err =>
      raise @runtime.RuntimeError::IoFailure("failed to read '\{path}': \{err}")
  }
  if res.length() < 2 {
    raise @runtime.RuntimeError::IoFailure(
      "unexpected filesystem read result for '\{path}'",
    )
  }
  match res[0] {
    "ok" => Some(res[1])
    "missing" => None
    "unavailable" =>
      raise @runtime.RuntimeError::Unavailable(
        "filesystem API (node:fs/promises) is unavailable in this JS runtime",
      )
    _ =>
      raise @runtime.RuntimeError::IoFailure(
        "failed to read '\{path}': \{res[1]}",
      )
  }
}
