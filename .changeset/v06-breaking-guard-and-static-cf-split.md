---
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-static": minor
"moonbit:unmbt/ciallo-static-cf": minor
---

Breaking API cleanup and static-cf package boundary split:
- `unmbt/ciallo` (**BREAKING**): replace the ignored `include_providers~ : Bool = false` parameter on `require_key_guard` with `local_only~ : Bool = false` (when `true`, only checks request-scoped locals via `ctx.get_local(key)` so `app.provide` / `Env` bindings cannot bypass the guard).
- `unmbt/ciallo-static` (**BREAKING**) & `unmbt/ciallo-static-cf` (new package): extract `CfAssetsSource` from `unmbt/ciallo-static/cf` into a dedicated `--target js` package `unmbt/ciallo-static-cf`, removing `unmbt/ciallo-js` from `unmbt/ciallo-static`'s top-level `moon.mod` dependencies.
