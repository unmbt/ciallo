///|
/// Opens an isolated in-memory SQLite database, applies `migrations` cleanly on the
/// underlying SQLite driver (supporting SQLite 12-step table-rebuild migrations with
/// `PRAGMA foreign_key_check;`, matching `wrangler d1 migrations apply`), optionally
/// wraps the resulting connection in `D1GuardDriver` (default `true` so Cloudflare D1
/// 100-bind-param & buffered-batch transaction limits are enforced during query/app
/// tests), invokes `f(db)`, and guarantees SQLite connection cleanup via
/// cancellation-safe `defer` on both normal return and errors.
pub async fn[R] with_memory_migrated_db(
  migrations : Array[MigrationFile],
  d1_guard~ : Bool = true,
  f : async (@orm_query.Db) -> R,
) -> R {
  let sqlite = @sqlite.SqliteDriver::open_memory()
  defer (@async.protect_from_cancel(() => sqlite.close()) catch { _ => () })
  ignore(
    apply_migrations(sqlite as &@driver.SqlDriver, migrations) catch {
      MigrateError::ApplyFailed(version~, message~) =>
        fail("migration '\{version}' failed: \{message}")
      MigrateError::ChecksumDrift(version~, expected~, actual~) =>
        fail(
          "migration '\{version}' checksum drift: expected \{expected}, got \{actual}",
        )
      err => raise err
    },
  )
  let driver : &@driver.SqlDriver = if d1_guard {
    @orm_testing.D1GuardDriver::D1GuardDriver(sqlite as &@driver.SqlDriver)
    as &@driver.SqlDriver
  } else {
    sqlite as &@driver.SqlDriver
  }
  let db = @orm_query.Db::Db(driver)
  f(db)
}
