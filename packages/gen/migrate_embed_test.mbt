///|
test "collect_migration_files supports Wrangler .sql and paired .up.sql/.down.sql with deterministic sort" {
  let entries = [
    ("README.md", "ignored"),
    (
      "0002_add_posts.up.sql", "CREATE TABLE posts (\r\n  id TEXT PRIMARY KEY,\r\n  title TEXT NOT NULL DEFAULT 'hello \"world\"'\r\n);\r\n",
    ),
    ("0002_add_posts.down.sql", "DROP TABLE posts;\n"),
    ("0001_init.sql", "CREATE TABLE users (id TEXT PRIMARY KEY);\n"),
    ("0003_indexes.up.sql", "CREATE INDEX idx_posts_title ON posts(title);"),
  ]
  let migs = @ciallo_gen.collect_migration_files(entries)
  assert_eq(migs.length(), 3)
  assert_eq(migs[0].version, "0001")
  assert_eq(migs[0].name, "init")
  assert_eq(migs[0].up_sql, "CREATE TABLE users (id TEXT PRIMARY KEY);\n")
  assert_eq(migs[0].down_sql, None)

  assert_eq(migs[1].version, "0002")
  assert_eq(migs[1].name, "add_posts")
  assert_eq(
    migs[1].up_sql,
    "CREATE TABLE posts (\n  id TEXT PRIMARY KEY,\n  title TEXT NOT NULL DEFAULT 'hello \"world\"'\n);\n",
  )
  assert_eq(migs[1].down_sql, Some("DROP TABLE posts;\n"))

  assert_eq(migs[2].version, "0003")
  assert_eq(migs[2].name, "indexes")
  assert_eq(migs[2].down_sql, None)
}

///|
test "collect_migration_files rejects duplicate versions, orphan down files, and mixed single+down" {
  // Duplicate versions across formats
  let dup = try {
    ignore(
      @ciallo_gen.collect_migration_files([
        ("0001_init.sql", "SELECT 1;"),
        ("0001_other.up.sql", "SELECT 2;"),
      ]),
    )
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("duplicate migration version")
    _ => false
  }
  assert_true(dup)

  // Orphan .down.sql
  let orphan = try {
    ignore(
      @ciallo_gen.collect_migration_files([
        ("0001_init.down.sql", "DROP TABLE x;"),
      ]),
    )
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("orphan down migration")
    _ => false
  }
  assert_true(orphan)

  // Single .sql paired with .down.sql
  let mixed = try {
    ignore(
      @ciallo_gen.collect_migration_files([
        ("0001_init.sql", "CREATE TABLE x (id INT);"),
        ("0001_init.down.sql", "DROP TABLE x;"),
      ]),
    )
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("cannot pair")
    _ => false
  }
  assert_true(mixed)
}

///|
test "generate_migrations_embed_source emits deterministic raw-multiline MoonBit code and validates identifiers" {
  let migs = @ciallo_gen.collect_migration_files([
    (
      "0002_quotes.up.sql", "INSERT INTO cfg VALUES ('a\\b', \"c\", '\\{raw}');\n",
    ),
    ("0002_quotes.down.sql", "DELETE FROM cfg;\n"),
    ("0001_init.sql", "CREATE TABLE cfg (\n  k TEXT,\n  v TEXT\n);\n"),
  ])
  let src = @ciallo_gen.generate_migrations_embed_source(
    migs,
    fn_name="flowboard_migrations",
    migrate_alias="mig",
  )
  assert_true(
    src.contains("pub fn flowboard_migrations() -> Array[@mig.MigrationFile] {"),
  )
  assert_true(src.contains("    #|CREATE TABLE cfg ("))
  assert_true(
    src.contains("    #|INSERT INTO cfg VALUES ('a\\b', \"c\", '\\{raw}');"),
  )
  assert_true(src.contains("down_sql: None,"))
  assert_true(src.contains("down_sql: Some(sql_1_down),"))
  // Deterministic across input orderings
  let migs_rev = @ciallo_gen.collect_migration_files([
    ("0001_init.sql", "CREATE TABLE cfg (\n  k TEXT,\n  v TEXT\n);\n"),
    ("0002_quotes.down.sql", "DELETE FROM cfg;\n"),
    (
      "0002_quotes.up.sql", "INSERT INTO cfg VALUES ('a\\b', \"c\", '\\{raw}');\n",
    ),
  ])
  let src2 = @ciallo_gen.generate_migrations_embed_source(
    migs_rev,
    fn_name="flowboard_migrations",
    migrate_alias="mig",
  )
  assert_eq(src, src2)

  // Empty migrations list
  let empty_src = @ciallo_gen.generate_migrations_embed_source([])
  assert_true(
    empty_src.contains(
      "pub fn app_migrations() -> Array[@migrate.MigrationFile] {\n  []\n}\n",
    ),
  )

  // Invalid identifiers rejected (uppercase, wildcard '_', and MoonBit keywords)
  for bad_ident in ["BadName", "_", "init", "main", "declare", "fn"] {
    let bad_fn = try {
      ignore(
        @ciallo_gen.generate_migrations_embed_source([], fn_name=bad_ident),
      )
      false
    } catch {
      @ciallo_gen.GenError::InvalidSource(..) => true
      _ => false
    }
    assert_true(bad_fn)
    let bad_alias = try {
      ignore(
        @ciallo_gen.generate_migrations_embed_source(
          [],
          migrate_alias=bad_ident,
        ),
      )
      false
    } catch {
      @ciallo_gen.GenError::InvalidSource(..) => true
      _ => false
    }
    assert_true(bad_alias)
  }
}
