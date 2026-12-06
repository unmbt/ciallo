///|
extern "js" fn js_fs_read_text_promise(
  path : String,
) -> @js_async.Promise[String?] =
  #| async (p) => {
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     return await fsp.readFile(p, "utf8");
  #|   } catch {
  #|     return undefined;
  #|   }
  #| }

///|
extern "js" fn js_fs_write_text_promise(
  path : String,
  content : String,
) -> @js_async.Promise[Bool] =
  #| async (p, c) => {
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     await fsp.writeFile(p, c, "utf8");
  #|     return true;
  #|   } catch {
  #|     return false;
  #|   }
  #| }

///|
async fn read_file_text(path : String) -> String {
  match js_fs_read_text_promise(path).wait() {
    Some(s) => s
    None => fail("failed to read file: \{path}")
  }
}

///|
async fn write_file_text(path : String, content : String) -> Unit {
  if !js_fs_write_text_promise(path, content).wait() {
    fail("failed to write file: \{path}")
  }
}
