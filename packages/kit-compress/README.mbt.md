# unmbt/ciallo-compress

Streaming HTTP response compression (`CompressBundle`, `compress_response`, `negotiate_encoding`, and pure MoonBit RFC 1951/1952/1950 `codec`) for `unmbt/ciallo`.

## Features

- RFC 9110 `Accept-Encoding` quality-value (`q=`) negotiation (`br > gzip > deflate > identity`).
- Deduplicated `Vary: Accept-Encoding` merging via `@http.Headers::append_vary`.
- Smart skip matrix: `min_bytes` threshold (default 1024), `Cache-Control: no-transform`, already-compressed responses, high-entropy binary MIME types, SSE default skip (with optional sync-flush), and anti-BREACH protection for authenticated/cookie responses.
- Pure MoonBit streaming `GzipStreamEncoder` & `ZlibStreamEncoder` with `Z_SYNC_FLUSH` working identically on Native, JS, Wasm, and Wasm-GC.
