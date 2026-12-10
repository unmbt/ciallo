///|
extern "js" fn js_sqlite_tmp_root() -> @js_async.Promise[String] =
  #| async () => {
  #|   const os = await import("node:os");
  #|   const path = await import("node:path");
  #|   const suffix = `${Date.now()}-${Math.floor(Math.random() * 1e9)}`;
  #|   return path.join(os.tmpdir(), `ciallo-sqlite-parent-${suffix}`);
  #| }

///|
extern "js" fn js_sqlite_rm_rf(dir : String) -> @js_async.Promise[Unit] =
  #| async (dir) => {
  #|   const fsp = await import("node:fs/promises");
  #|   try { await fsp.rm(dir, { recursive: true, force: true }); } catch (_) {}
  #| }

///|
async test "TASK-06 (js): SqliteDriver::open auto-creates nested parent directories and respects create_parent_dirs=false" {
  let root = js_sqlite_tmp_root().wait()
  let db_path = "\{root}/a/b/c/test.db"
  defer @async.protect_from_cancel(() => js_sqlite_rm_rf(root).wait())

  // 1. Default create_parent_dirs=true creates nested a/b/c automatically
  let driver = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(path=db_path),
  )
  defer @async.protect_from_cancel(() => driver.close())
  ignore(@driver.SqlDriver::execute(driver, "CREATE TABLE kv (k TEXT)", []))
  ignore(
    @driver.SqlDriver::execute(driver, "INSERT INTO kv (k) VALUES (?)", [
      @orm_schema.SqlValue::Text("hello-js"),
    ]),
  )
  let rows = @driver.SqlDriver::query_rows(driver, "SELECT k FROM kv", [])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get_at(0), @orm_schema.SqlValue::Text("hello-js"))

  // 2. create_parent_dirs=false fails when parent dir does not exist
  let missing_path = "\{root}/no_such_dir/sub/fail.db"
  let failed = try {
    let d2 = @sqlite.SqliteDriver::open(
      @sqlite.SqliteConfig::SqliteConfig(
        path=missing_path,
        create_parent_dirs=false,
      ),
    )
    defer @async.protect_from_cancel(() => d2.close())
    ignore(@driver.SqlDriver::execute(d2, "CREATE TABLE x (id INT)", []))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}
