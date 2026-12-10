///|
async test "TASK-06 (native): SqliteDriver::open auto-creates nested parent directories and respects create_parent_dirs=false" {
  let root = "_build/_sqlite_parent_dir_native_\{@async.now()}"
  let db_path = "\{root}/a/b/c/test.db"
  defer @async.protect_from_cancel(() => {
    @fs.remove(root, recursive=true) catch {
      _ => ()
    }
  })

  // 1. Default create_parent_dirs=true creates nested a/b/c automatically
  let driver = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(path=db_path),
  )
  defer @async.protect_from_cancel(() => driver.close())
  ignore(@driver.SqlDriver::execute(driver, "CREATE TABLE kv (k TEXT)", []))
  ignore(
    @driver.SqlDriver::execute(driver, "INSERT INTO kv (k) VALUES (?)", [
      @orm_schema.SqlValue::Text("hello"),
    ]),
  )
  let rows = @driver.SqlDriver::query_rows(driver, "SELECT k FROM kv", [])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get_at(0), @orm_schema.SqlValue::Text("hello"))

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
