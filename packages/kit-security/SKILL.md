---
name: ciallo-security
description: Use when adding CORS, Helmet, CSRF, JWT (HS256/EdDSA/ES256/RS256 + JWKS), PASETO v4.local, stateful KV TokenSession + permission/SafeAuth guards, AeadKeyRing rotation encryption, Unicode display masking, Argon2id/PBKDF2 password hashing, or RBAC/ABAC route guards to a ciallo App.
---

# unmbt/ciallo-security

## Key APIs
- `sign_jwt_hs256` / `verify_jwt_hs256`, `JwksVerifier`, and `paseto_v4_encrypt` / `paseto_v4_decrypt`.
- `Argon2idHasher` (default 4 MiB/3 iters; presets `owasp()` / `testing()`, recommended for Native/Node) & `Pbkdf2Hasher` (default 100k iters; presets `owasp()` / `edge_worker()` / `testing()`) (`PasswordHasher` trait).
- `validate_secret_strength` & `derive_session_key_checked` (production secret length/entropy fail-fast guards; `CsrfBundle` enforces `validate_secret_strength` when `secret` is provided).
- `TokenSessionManager`, `TokenSessionRecord`, `TokenSessionBundle` (`token_session_key`, `token_session_manager_key`), `ConcurrentLoginPolicy`.
- `AeadKeyRing` (multi-`keyId` ChaCha20-Poly1305 `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>` envelopes with AAD & key rotation).
- Unicode-safe masking: `mask_keep`, `mask_phone`, `mask_id_card`, `mask_email`, `mask_bank_card`, `mask_name`.
- `mount_cors` (`reject_disallowed_preflight`, `allow_localhost_any_port`), `HelmetBundle`, `CsrfBundle` (`ensure_csrf`, `rotate_csrf`, `CsrfIssuer`, `csrf_issuer_key`), `SessionBundle` (`derive_session_key`, `host_cookie_name`), `jwt_auth_guard`, `require_authenticated`, `require_roles`, `require_any_role`, `require_permission`, `require_any_permission`, `require_all_permissions`, `require_safe_once`, `require_policy`.
