---
"unmbt/webstd": minor
"unmbt/ciallo": minor
"unmbt/ciallo-native": minor
"unmbt/ciallo-js": minor
"unmbt/ciallo-data": minor
"unmbt/ciallo-redis": minor
"unmbt/ciallo-redis-plugin": minor
"unmbt/ciallo-config": minor
"unmbt/ciallo-security": minor
"unmbt/ciallo-resilience": minor
"unmbt/ciallo-queue": minor
"unmbt/ciallo-blob": minor
"unmbt/ciallo-compress": minor
---

v0.5 Round 3 Wave 3–Wave 5 (ADR-023, ADR-024, ADR-025):
- `ciallo-security` (ADR-023): add stateful `&@runtime.KvStore`-backed `TokenSessionManager`/`TokenSessionBundle` (SHA-256 token key isolation, sliding TTL, `ConcurrentLoginPolicy`, `revoke_subject`, atomic `grant_safe_token`/`consume_safe_token`), fine-grained guards (`require_authenticated`, `require_permission*`, `require_safe_once` returning 403 `SAFE_AUTH_REQUIRED`), `CorsOptions` (`reject_disallowed_preflight`, `allow_localhost_any_port`), multi-key `AeadKeyRing` with AAD envelope rotation, and Unicode code-point-safe `mask_*` helpers.
- `ciallo-resilience` & `ciallo-config` (ADR-023): add `default_concurrency_bypass`, `concurrency_limit_guard` (503 + `X-Trace-Id` + CORS preservation), atomic `repeat_submit_guard`, and `parse_dotenv` / `ConfigLoader::with_dotenv`.
- `ciallo-redis` & `ciallo-redis-plugin` (ADR-024): default `RedisConfig.protocol_version` to RESP2 for Redis 3.0+ compatibility (with RESP3→RESP2 fallback), add `RedisLock`/`RedisLockLease` (`try_acquire`, `acquire`, `with_lock`, atomic Lua `extend_ttl`/`release`), align `RedisKvStore` with full `@runtime.KvStore` semantics, and inject `lock_key`.
- `ciallo-queue` (ADR-024): add 6-field `CronExpr::parse_with_seconds`, pure-calendar `next_run_ms`/`next_n_runs_ms` with `tz_offset_mins`, and resident `@runtime.Lifecycle` `CronRunner` with dynamic job management, concurrency/reentrancy guards, lock/audit hooks, and bounded graceful drain.
- `webstd`, `ciallo`, `ciallo-native`, `ciallo-js`, `ciallo-blob`, `ciallo-data`, `ciallo-compress` (ADR-025): add RFC 9110 `ByteRange`/`parse_byte_range` and `filter_hop_by_hop_headers`, `HttpSendOptions`/`HttpClient::send_with_options` with true bidirectional streaming across Native and JS (`ReadableStream` + `duplex: "half"`, `idle_read_timeout_ms`, `max_response_bytes`, `decompress`), `Context::etag_matches`/`stream_file_response` (200/206/304/416), `BlobStore` streaming extensions (`head`/`put_stream`/`get_stream`), pure MoonBit AWS SigV4 `S3BlobStore` and `BlobRegistry`, byte-weighted LRU+`SingleFlight` `WeightedCache[K, V]`, and zip-bomb-protected streaming `InflateStreamDecoder`.
