---
name: ciallo-driver-d1
description: Use when connecting unmbt/ciallo-orm to Cloudflare D1 on the JS target.
---

# unmbt/ciallo-driver-d1

## Rules
- Targets `--target js` only; extract and wrap Cloudflare Workers `env.DB` directly via `D1Driver::from_env(js_env, key="DB")` (or `D1Database::from_env(js_env)` -> `D1Driver::D1Driver(db)`) with zero manual `extern "js"` glue and zero dependency on `unmbt/ciallo-js`, then pass into `@orm.Db::Db(driver)`.
- Uses `Sqlite` dialect (`?` placeholders) and maps D1 unique/FK constraint errors into `@ciallo_data/codec.DataError`.
