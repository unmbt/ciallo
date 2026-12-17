---
name: unmbt-ciallo-compress
description: Streaming HTTP response compression bundle (gzip/deflate, Accept-Encoding q-weight negotiation, deduplicated Vary, anti-BREACH policy) for unmbt/ciallo.
---

# unmbt/ciallo-compress

## Quick Usage

- Mount via `app.use_bundle(@ciallo_compress.CompressBundle::CompressBundle(options~))`.
- Use `unmbt/ciallo-compress/codec` for pure 4-target `gzip_compress`/`gzip_decompress`, `zlib_compress`/`zlib_decompress`, `GzipStreamEncoder`, `ZlibStreamEncoder`, and bounded-memory streaming `InflateStreamDecoder` (`push`/`finish`/`reset` with `max_output_bytes` and `max_ratio` zip-bomb protection).
