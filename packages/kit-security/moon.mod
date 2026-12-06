name = "unmbt/ciallo-security"

version = "0.4.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [
  "security",
  "jwt",
  "paseto",
  "argon2",
  "cors",
  "csrf",
  "rbac",
  "ciallo",
]

description = "Pure MoonBit CORS, Fetch Metadata + Signed CSRF, Helmet, JWT (HS256/EdDSA/ES256/RS256 + JWKS SingleFlight), PASETO v4.local, ChaCha20-Poly1305 SessionCookie, Argon2id/PBKDF2, and RBAC/ABAC guards for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.3.0",
  "unmbt/ciallo@0.4.0",
  "unmbt/ciallo-config@0.3.0",
  "unmbt/ciallo-data@0.3.0",
}
