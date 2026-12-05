---
"moonbit:unmbt/webstd": minor
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-static": minor
"moonbit:unmbt/ciallo-compress": minor
"moonbit:unmbt/ciallo-security": minor
"moonbit:unmbt/ciallo-orm": minor
"moonbit:unmbt/ciallo-gen": minor
"moonbit:unmbt/ciallo-mcp": patch
---

Implement Sprint 2 (P1) full-stack web infrastructure, security, and codegen upgrades:
- `unmbt/webstd`: add RFC 8439 ChaCha20-Poly1305 AEAD (`poly1305_mac`, `chacha20_poly1305_encrypt`, `chacha20_poly1305_decrypt`), FIPS 180-4 `sha512`/`sha512_hex`, and deduplicated `Headers::append_vary`.
- `unmbt/ciallo-static`: add static asset serving and 4-target embedded VFS (`vfs/`), including path traversal & Windows NTFS/DOS device guards, MIME mapping, RFC 9110 `ETag`/`If-None-Match` (`304`), `If-Modified-Since` (`304`, IMF-fixdate/RFC 850/asctime), `Range`/`If-Range` (`206`/`416`), precompressed `.br`/`.gz` negotiation, and fingerprinted immutable cache headers.
- `unmbt/ciallo-compress`: add streaming & buffered HTTP response compression (`CompressBundle`) with RFC 9110 `Accept-Encoding` `q=` weight negotiation (including `identity` preference), deduplicated `Vary` merging, smart skip matrix (`206`, `Content-Range`, `no-transform`, SSE, binary MIME), anti-BREACH protection, and pure MoonBit 4-target RFC 1951/1952/1950 `codec/` with incremental `Z_SYNC_FLUSH`.
- `unmbt/ciallo-security`: add asymmetric JWT verification (`EdDSA`/Ed25519 with small-order rejection, `ES256`/P-256, `RS256`/RSA with 2048..8192-bit anti-DoS bounds), `SingleFlight` remote `JwksVerifier` with `use`/`key_ops`/`allowed_algs` enforcement and cooldowns, `aud` string/array compatibility, 2-layer Fetch Metadata + HMAC-signed `__Host-csrf` + form `_csrf` guard, and ChaCha20-Poly1305 AEAD encrypted `SessionBundle` with key rotation and fail-closed CSPRNG.
- `unmbt/ciallo`, `unmbt/ciallo-gen`, `unmbt/ciallo-orm`, & `unmbt/ciallo-mcp`: add `SchemaNode::Union` `discriminator` support with OpenAPI 3.1 `oneOf`+`discriminator`, discriminator-aware validation/normalization in `validate_json`/`CompiledSchema`, Tagged Union ADT codegen (`#ciallo.serde(tag = "...")`, `#ciallo.rename(...)`, `eden --target ts|mbt`), ORM batch `insert_many`/`upsert` (`ON CONFLICT` / `INSERT IGNORE` + dialect parameter-cap chunking), and composite-key cursor pagination.
