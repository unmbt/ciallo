///|
extern "js" fn js_node_gunzip(data : Bytes) -> Bytes =
  #| (bytes) => {
  #|   const zlib = require("node:zlib");
  #|   const out = zlib.gunzipSync(Buffer.from(bytes));
  #|   return new Uint8Array(out.buffer, out.byteOffset, out.byteLength);
  #| }

///|
extern "js" fn js_node_inflate(data : Bytes) -> Bytes =
  #| (bytes) => {
  #|   const zlib = require("node:zlib");
  #|   const out = zlib.inflateSync(Buffer.from(bytes));
  #|   return new Uint8Array(out.buffer, out.byteOffset, out.byteLength);
  #| }

///|
extern "js" fn js_node_gzip(data : Bytes) -> Bytes =
  #| (bytes) => {
  #|   const zlib = require("node:zlib");
  #|   const out = zlib.gzipSync(Buffer.from(bytes));
  #|   return new Uint8Array(out.buffer, out.byteOffset, out.byteLength);
  #| }

///|
test "Node.js zlib interoperability for gzip, zlib, streaming sync-flush, and dynamic Huffman inflate" {
  let sb = StringBuilder()
  for i in 0..<40 {
    sb.write_string(
      "ciallo-zlib-interop-row-\{i}:{\"alpha\":123,\"beta\":\"repeated\"}\n",
    )
  }
  let raw : Array[Byte] = []
  for ch in sb.to_string() {
    raw.push(ch.to_int().to_byte())
  }
  let payload = Bytes::from_array(raw)

  // Our gzip/zlib -> Node zlib
  let gz = @codec.gzip_compress(payload[:])
  assert_eq(js_node_gunzip(gz), payload)
  let zl = @codec.zlib_compress(payload[:])
  assert_eq(js_node_inflate(zl), payload)

  // Our streaming sync-flush gzip -> Node zlib
  let enc = @codec.GzipStreamEncoder::GzipStreamEncoder()
  let buf = Buffer()
  buf.write_bytesview(enc.push(payload[:100])[:])
  buf.write_bytesview(enc.push(payload[100:])[:])
  buf.write_bytesview(enc.finish()[:])
  assert_eq(js_node_gunzip(buf.to_bytes()), payload)

  // Node zlib gzip (dynamic Huffman) -> our gzip_decompress
  let node_gz = js_node_gzip(payload)
  assert_eq(@codec.gzip_decompress(node_gz[:]), payload)
}
