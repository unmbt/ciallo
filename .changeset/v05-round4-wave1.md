---
"unmbt/ciallo-config": minor
"unmbt/ciallo-actuator": minor
"unmbt/ciallo-orm": minor
"unmbt/ciallo-redis-plugin": minor
"unmbt/webstd": minor
"unmbt/ciallo-problem": minor
"unmbt/ciallo-redis": minor
---

v0.5 Round 4 Wave 1 (security encapsulation & foundational helpers):
- `unmbt/ciallo-config`: make `Secret[T].value` private (requiring explicit `.expose()`); enhance `coerce_env_json` to trim `Boolean`/`Integer`/`Number` strings, split CSV strings into `Array(String)` for `.env`/process env layers, and treat blank `.env`/env strings as omitted for optional fields or `null` for required `Nullable` fields while preserving required non-empty `String` checks.
- `unmbt/ciallo-actuator`, `unmbt/ciallo-orm`, `unmbt/ciallo-redis-plugin`: deduplicate readiness probes in `run_readiness_probes` / `/readyz` by `check_name()` (last-registered wins, preserving first-seen order); export built-in `SqlHealthCheck` (recording dialect and `elapsed_micros`) and `RedisHealthCheck`.
- `unmbt/webstd`: add incremental streaming `Sha256State` and `Sha512State` (`Sha256State`/`Sha512State`, `update`, `finalize`, `finalize_hex`, `reset`, `clone`) aligned with `Poly1305State`.
- `unmbt/ciallo-problem` & `unmbt/ciallo-redis`: add `#callsite`-annotated HTTP status builders (`bad_request`, `unauthorized`, `forbidden`, `not_found`, `unprocessable_entity`, `too_many_requests`, `internal`); add `RedisConfig::from_url` supporting `redis://`/`rediss://`, percent-encoded credentials via `unmbt/webstd/url`, bracketed IPv6 hosts, `/db`, and default RESP2 (`protocol_version = 2`).
