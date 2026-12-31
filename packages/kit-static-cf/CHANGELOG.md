# unmbt/ciallo-static-cf

## 0.6.0 - 2026-12-31

### Minor Changes

- [`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546) Thanks [@Wyatex](https://github.com/Wyatex)! - Breaking API cleanup and static-cf package boundary split:
  - `unmbt/ciallo` (**BREAKING**): replace the ignored `include_providers~ : Bool = false` parameter on `require_key_guard` with `local_only~ : Bool = false` (when `true`, only checks request-scoped locals via `ctx.get_local(key)` so `app.provide` / `Env` bindings cannot bypass the guard).
  - `unmbt/ciallo-static` (**BREAKING**) & `unmbt/ciallo-static-cf` (new package): extract `CfAssetsSource` from `unmbt/ciallo-static/cf` into a dedicated `--target js` package `unmbt/ciallo-static-cf`, removing `unmbt/ciallo-js` from `unmbt/ciallo-static`'s top-level `moon.mod` dependencies.

### Patch Changes

- Updated dependencies [[`5fcf9ac`](https://github.com/unmbt/ciallo/commit/5fcf9ac461fb695d75db29a3e89bc050e09aa5d2), [`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546), [`3501e43`](https://github.com/unmbt/ciallo/commit/3501e432dceb6dbf091ba9a42c9d5b46ee0a7f20)]:
  - unmbt/ciallo@0.6.0
  - unmbt/ciallo-js@0.6.0
  - unmbt/ciallo-static@0.6.0

## 0.5.0

- Extracted `CfAssetsSource` from `unmbt/ciallo-static/cf` into a dedicated `--target js` package so `unmbt/ciallo-static` stays free of `js-only` dependencies.
