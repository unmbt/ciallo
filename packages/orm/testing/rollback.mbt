///|
/// Database integration test transaction auto-rollback fixture (inspired by `sqlx::test`):
/// regardless of normal return, assertion failure, or fiber cancellation, forces `ROLLBACK`
/// via `defer + protect_from_cancel` so test cases never leak mutations.
#callsite(autofill(loc))
pub async fn[R] with_rollback_tx(
  db : @orm_query.Db,
  loc~ : SourceLoc,
  body : async (@orm_query.DbTx) -> R,
) -> R {
  db.transaction_rollback_only(loc~, body)
}

///|
/// Single-connection `SAVEPOINT` proxy `Db` fixture for full HTTP `App` integration tests:
/// allows `App` handlers receiving the scoped `Db` to read uncommitted test fixtures and
/// run nested `db.transaction(...)` calls (transparently mapped to `SAVEPOINT` / `RELEASE`),
/// while rolling back the entire outer transaction on exit with zero cross-test pollution.
#callsite(autofill(loc))
pub async fn[R] with_rollback_db(
  db : @orm_query.Db,
  loc~ : SourceLoc,
  body : async (@orm_query.Db) -> R,
) -> R {
  db.with_rollback_db(loc~, body)
}
