///|
fn make_pattern_bytes(len : Int32) -> Bytes {
  Bytes::makei(len, i => ((i * 31 + 17) & 0xFF).to_byte())
}

///|
async fn collect_stream_with_max_chunk(
  stream : @http.ByteStream,
) -> (Bytes, Int32, Int32) {
  let out : Array[Byte] = []
  let mut chunks : Int32 = 0
  let mut max_chunk : Int32 = 0
  for ;; {
    match (stream.next_chunk)() {
      None => break
      Some(c) => {
        chunks += 1
        if c.length() > max_chunk {
          max_chunk = c.length()
        }
        for i in 0..<c.length() {
          out.push(c[i])
        }
      }
    }
  }
  (Bytes::from_array(out), chunks, max_chunk)
}

///|
test "AWS SigV4 matches official AWS S3 GET, S3 PUT, and General test vectors" {
  // 1. Official AWS S3 Documentation Example: GET Object with Range header
  // https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html
  let s3_get = @blob.sign_aws_v4(
    meth="GET",
    canonical_uri="/test.txt",
    headers=[
      ("Host", "examplebucket.s3.amazonaws.com"),
      ("Range", "bytes=0-9"),
      (
        "x-amz-content-sha256", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      ),
      ("x-amz-date", "20130524T000000Z"),
    ],
    payload_hash="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    access_key_id="AKIAIOSFODNN7EXAMPLE",
    secret_access_key=@config.Secret::Secret(
      "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    ),
    region="us-east-1",
    service="s3",
    amz_date="20130524T000000Z",
  )
  assert_eq(
    s3_get.signature,
    "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41",
  )
  assert_eq(s3_get.signed_headers, "host;range;x-amz-content-sha256;x-amz-date")
  assert_eq(
    s3_get.authorization,
    "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41",
  )

  // 2. Official AWS S3 Documentation Example: PUT Object ("test$file.text")
  let put_uri = "/" + @blob.aws_uri_encode("test$file.text", encode_slash=false)
  assert_eq(put_uri, "/test%24file.text")
  let s3_put = @blob.sign_aws_v4(
    meth="PUT",
    canonical_uri=put_uri,
    headers=[
      ("Date", "Fri, 24 May 2013 00:00:00 GMT"),
      ("Host", "examplebucket.s3.amazonaws.com"),
      (
        "x-amz-content-sha256", "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072",
      ),
      ("x-amz-date", "20130524T000000Z"),
      ("x-amz-storage-class", "REDUCED_REDUNDANCY"),
    ],
    payload_hash="44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072",
    access_key_id="AKIAIOSFODNN7EXAMPLE",
    secret_access_key=@config.Secret::Secret(
      "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    ),
    region="us-east-1",
    service="s3",
    amz_date="20130524T000000Z",
  )
  assert_eq(
    s3_put.signature,
    "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd",
  )

  // 3. Official AWS SigV4 Test Suite: get-vanilla
  let vanilla = @blob.sign_aws_v4(
    meth="GET",
    canonical_uri="/",
    headers=[
      ("Host", "example.amazonaws.com"),
      ("X-Amz-Date", "20150830T123600Z"),
    ],
    payload_hash="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    access_key_id="AKIDEXAMPLE",
    secret_access_key=@config.Secret::Secret(
      "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
    ),
    region="us-east-1",
    service="service",
    amz_date="20150830T123600Z",
  )
  assert_eq(
    vanilla.signature,
    "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31",
  )

  // 4. UTC date formatting and UTF-8 URI encoding
  assert_eq(
    @blob.format_amz_date(1_369_353_600_000L),
    ("20130524T000000Z", "20130524"),
  )
  assert_eq(
    @blob.aws_uri_encode("dir/报告 1.pdf", encode_slash=false),
    "dir/%E6%8A%A5%E5%91%8A%201.pdf",
  )
}

///|
struct MockS3Entry {
  content_type : String
  data : Bytes
  etag : String
  last_modified : String
}

///|
struct MockS3HttpClient {
  objects : Map[String, MockS3Entry]
  recorded : Array[(String, String, String, String, Bool)] // (method, url, host, payload_sha, stream_response)
  mut fail_next_status : Int32?
}

///|
fn MockS3HttpClient::MockS3HttpClient() -> MockS3HttpClient {
  { objects: Map([]), recorded: [], fail_next_status: None, }
}

///|
async fn MockS3HttpClient::handle(
  self : MockS3HttpClient,
  req : @http.Request,
  opts : @runtime.HttpSendOptions,
) -> @http.Response raise @runtime.RuntimeError {
  let auth = req.header("authorization").unwrap_or("")
  if !auth.has_prefix("AWS4-HMAC-SHA256 Credential=") ||
    !auth.contains("Signature=") {
    return @http.Response::empty(status=403)
  }
  let host = req.header("host").unwrap_or("")
  let sha = req.header("x-amz-content-sha256").unwrap_or("")
  let obj_key = "\{host}\{req.url.path}"
  self.recorded.push(
    (req.meth.as_str(), req.url.href(), host, sha, opts.stream_response),
  )
  match self.fail_next_status {
    Some(code) => {
      self.fail_next_status = None
      return @http.Response::empty(status=code)
    }
    None => ()
  }
  match req.meth {
    @http.Method::Put => {
      let data = req.body.read_all_bytes() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "mock s3 put stream error: \{(err : Error).to_string()}",
          )
      }
      let ct = req.header("content-type").unwrap_or("application/octet-stream")
      let etag = "\"mock-etag-\{data.length()}\""
      self.objects[obj_key] = {
        content_type: ct,
        data,
        etag,
        last_modified: "Fri, 24 May 2013 00:00:00 GMT",
      }
      let h = @http.Headers::Headers()
      h.set("etag", etag)
      @http.Response::Response(status=200, headers=h, body=@http.Body::Empty)
    }
    @http.Method::Head =>
      match self.objects.get(obj_key) {
        None => @http.Response::empty(status=404)
        Some(entry) => {
          let h = @http.Headers::Headers()
          h.set("content-type", entry.content_type)
          h.set("content-length", entry.data.length().to_string())
          h.set("etag", entry.etag)
          h.set("last-modified", entry.last_modified)
          @http.Response::Response(
            status=200,
            headers=h,
            body=@http.Body::Empty,
          )
        }
      }
    @http.Method::Get =>
      match self.objects.get(obj_key) {
        None => @http.Response::empty(status=404)
        Some(entry) => {
          let total = entry.data.length().to_int64()
          let h = @http.Headers::Headers()
          h.set("content-type", entry.content_type)
          h.set("etag", entry.etag)
          h.set("last-modified", entry.last_modified)
          let (status, slice) = match req.header("range") {
            Some(range_hdr) =>
              match @http.parse_byte_range(range_hdr, total) {
                @http.RangeResult::Single(r) => {
                  h.set("content-range", r.to_content_range_header(total))
                  h.set("content-length", r.length().to_string())
                  (
                    206,
                    entry.data[r.start.to_int():r.end.to_int() + 1].to_owned(),
                  )
                }
                @http.RangeResult::Unsatisfiable =>
                  return @http.Response::empty(status=416)
                _ => {
                  h.set("content-length", total.to_string())
                  (200, entry.data)
                }
              }
            None => {
              h.set("content-length", total.to_string())
              (200, entry.data)
            }
          }
          let body = if opts.stream_response {
            // Yield in bounded 64KiB chunks like NativeHttpClient / FetchHttpClient
            let chunks : Array[Bytes] = []
            let mut off = 0
            while off < slice.length() {
              let rem = slice.length() - off
              let take = if rem > 65536 { 65536 } else { rem }
              chunks.push(slice[off:off + take].to_owned())
              off += take
            }
            @http.Body::Stream(@http.ByteStream::from_chunks(chunks))
          } else {
            @http.Body::Bytes(slice)
          }
          @http.Response::Response(status~, headers=h, body~)
        }
      }
    @http.Method::Delete => {
      self.objects.remove(obj_key)
      @http.Response::empty(status=204)
    }
    _ => @http.Response::empty(status=405)
  }
}

///|
impl @runtime.HttpClient for MockS3HttpClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.handle(req, @runtime.HttpSendOptions::HttpSendOptions())
}

///|
impl @runtime.HttpClient for MockS3HttpClient with fn send_with_options(
  self,
  req,
  opts,
) -> @http.Response raise @runtime.RuntimeError {
  self.handle(req, opts)
}

///|
async test "S3BlobStore supports path-style & virtual-hosted PUT/PUT-stream/GET/GET-stream/Range/HEAD/DELETE" {
  let mock = MockS3HttpClient::MockS3HttpClient()
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_369_353_600_000_000L, // 2013-05-24T00:00:00Z
    step_micros=0L,
  )
  let s3 = @blob.S3BlobStore::S3BlobStore(
    client=mock as &@runtime.HttpClient,
    endpoint="http://127.0.0.1:9000",
    region="us-east-1",
    bucket="my-bucket",
    access_key_id="AKIAIOSFODNN7EXAMPLE",
    secret_access_key=@config.Secret::Secret(
      "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    ),
    path_style=true,
    key_prefix="tenant-a",
    max_bytes=200_000L,
    clock~,
  )

  // Missing object returns None
  assert_eq(s3.head(key="missing.bin"), None)
  assert_eq(s3.get(key="missing.bin"), None)
  assert_true(s3.get_stream(key="missing.bin") is None)

  // 1. Buffered PUT + HEAD + GET
  s3.put(key="docs/hello.txt", content_type="text/plain", data=b"hello s3")
  assert_eq(mock.recorded[mock.recorded.length() - 1].0, "PUT")
  assert_eq(
    mock.recorded[mock.recorded.length() - 1].1,
    "http://127.0.0.1:9000/my-bucket/tenant-a/docs/hello.txt",
  )

  match s3.head(key="docs/hello.txt") {
    Some(meta) => {
      assert_eq(meta.content_type, "text/plain")
      assert_eq(meta.size, 8L)
      assert_eq(meta.etag, Some("\"mock-etag-8\""))
      assert_eq(meta.last_modified_ms, Some(1_369_353_600_000L))
    }
    None => fail("expected head metadata")
  }
  assert_eq(
    s3.get(key="docs/hello.txt"),
    Some(
      @blob.BlobObject::BlobObject(content_type="text/plain", data=b"hello s3"),
    ),
  )

  // 2. Streaming PUT (UNSIGNED-PAYLOAD) with 150KiB multi-chunk payload
  let payload = make_pattern_bytes(150_000)
  let up_chunks : Array[Bytes] = [
    payload[0:50_000].to_owned(),
    payload[50_000:100_000].to_owned(),
    payload[100_000:150_000].to_owned(),
  ]
  let put_meta = s3.put_stream(
    key="videos/clip.bin",
    content_type="application/octet-stream",
    content_length=150_000L,
    stream=@http.ByteStream::from_chunks(up_chunks),
  )
  assert_eq(put_meta.size, 150_000L)
  assert_eq(mock.recorded[mock.recorded.length() - 1].3, "UNSIGNED-PAYLOAD")

  // 3. Streaming GET (full, bounded 64KiB chunks)
  match s3.get_stream(key="videos/clip.bin") {
    Some((meta, stream)) => {
      assert_eq(meta.size, 150_000L)
      assert_eq(mock.recorded[mock.recorded.length() - 1].4, true)
      let (got, chunks, max_chunk) = collect_stream_with_max_chunk(stream)
      assert_eq(got, payload)
      assert_eq(chunks, 3)
      assert_true(max_chunk <= 65536)
    }
    None => fail("expected stream")
  }

  // 4. Streaming GET with Range crossing 64KiB boundary
  let range = @http.ByteRange::ByteRange(start=60_000L, end=130_000L)
  match s3.get_stream(key="videos/clip.bin", range~) {
    Some((meta, stream)) => {
      // Total size extracted from Content-Range: bytes 60000-130000/150000
      assert_eq(meta.size, 150_000L)
      let (slice, chunks, max_chunk) = collect_stream_with_max_chunk(stream)
      assert_eq(slice, payload[60_000:130_001].to_owned())
      assert_eq(chunks, 2)
      assert_true(max_chunk <= 65536)
    }
    None => fail("expected ranged stream")
  }

  // 5. Streaming PUT exceeding max_bytes raises TooLarge
  let too_big_stream = @http.ByteStream::from_chunks([
    Bytes::make(120_000, b'X'),
    Bytes::make(120_000, b'Y'),
  ])
  let rejected = try {
    ignore(
      s3.put_stream(
        key="too-big.bin",
        content_type="application/octet-stream",
        stream=too_big_stream,
      ),
    )
    false
  } catch {
    @blob.BlobError::TooLarge(_) => true
    _ => false
  }
  assert_true(rejected)

  // 6. DELETE removes object
  s3.delete(key="docs/hello.txt")
  assert_eq(s3.head(key="docs/hello.txt"), None)

  // 7. Virtual-hosted style (Aliyun OSS / Tencent COS / AWS S3)
  let vhost_s3 = @blob.S3BlobStore::S3BlobStore(
    client=mock as &@runtime.HttpClient,
    endpoint="https://oss-cn-hangzhou.aliyuncs.com",
    region="cn-hangzhou",
    bucket="prod-assets",
    access_key_id="AKID",
    secret_access_key=@config.Secret::Secret("SECRET"),
    path_style=false,
    clock~,
  )
  vhost_s3.put(key="img/logo.png", content_type="image/png", data=b"PNG!")
  let last_rec = mock.recorded[mock.recorded.length() - 1]
  assert_eq(
    last_rec.1,
    "https://prod-assets.oss-cn-hangzhou.aliyuncs.com/img/logo.png",
  )
  assert_eq(last_rec.2, "prod-assets.oss-cn-hangzhou.aliyuncs.com")
}

///|
/// Minimal legacy BlobStore implementing ONLY put/get/delete to verify 100% trait default compatibility.
struct MinimalLegacyStore {
  data : Map[String, @blob.BlobObject]
}

///|
impl @blob.BlobStore for MinimalLegacyStore with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise @blob.BlobError {
  self.data[key] = @blob.BlobObject::BlobObject(content_type~, data~)
}

///|
impl @blob.BlobStore for MinimalLegacyStore with fn get(self, key~ : String) -> @blob.BlobObject? raise @blob.BlobError {
  self.data.get(key)
}

///|
impl @blob.BlobStore for MinimalLegacyStore with fn delete(self, key~ : String) -> Unit raise @blob.BlobError {
  self.data.remove(key)
}

///|
async test "MemoryBlobStore streaming/Range, legacy default methods, and Core stream_file_response 206/416/304" {
  // 1. MemoryBlobStore 160KiB streaming put/get + Range + bounded 64KiB chunks
  let mem = @blob.MemoryBlobStore::MemoryBlobStore(max_bytes=200_000L)
  let big = make_pattern_bytes(160_000)
  let put_meta = mem.put_stream(
    key="archive/data.bin",
    content_type="application/octet-stream",
    content_length=160_000L,
    stream=@http.ByteStream::from_chunks([
      big[0:40_000].to_owned(),
      big[40_000:120_000].to_owned(),
      big[120_000:160_000].to_owned(),
    ]),
  )
  assert_eq(put_meta.size, 160_000L)
  assert_true(put_meta.etag is Some(_))

  match mem.get_stream(key="archive/data.bin") {
    Some((meta, stream)) => {
      assert_eq(meta.size, 160_000L)
      let (got, chunks, max_chunk) = collect_stream_with_max_chunk(stream)
      assert_eq(got, big)
      assert_eq(chunks, 3)
      assert_true(max_chunk <= 65536)
    }
    None => fail("expected memory stream")
  }

  // Range slice
  match
    mem.get_stream(
      key="archive/data.bin",
      range=@http.ByteRange::ByteRange(start=1000L, end=1099L),
    ) {
    Some((_, stream)) => {
      let (slice, _, _) = collect_stream_with_max_chunk(stream)
      assert_eq(slice, big[1000:1100].to_owned())
    }
    None => fail("expected ranged memory stream")
  }

  // 2. Legacy BlobStore (only put/get/delete) inherits head/put_stream/get_stream seamlessly
  let legacy : &@blob.BlobStore = MinimalLegacyStore::{ data: Map([]), }
  let lm = legacy.put_stream(
    key="legacy.txt",
    content_type="text/plain",
    stream=@http.ByteStream::from_chunks([b"abc", b"def"]),
  )
  assert_eq(lm.size, 6L)
  match legacy.head(key="legacy.txt") {
    Some(h) => assert_eq(h.size, 6L)
    None => fail("expected legacy head")
  }
  match
    legacy.get_stream(
      key="legacy.txt",
      range=@http.ByteRange::ByteRange(start=2L, end=4L),
    ) {
    Some((_, s)) => {
      let (slice, _, _) = collect_stream_with_max_chunk(s)
      assert_eq(slice, b"cde")
    }
    None => fail("expected legacy get_stream")
  }

  // 3. End-to-end HTTP Range 206 / 416 / 304 via Context::stream_file_response
  let app = @core.App::App()
    .use_bundle(@blob.bundle(mem as &@blob.BlobStore))
    .get("/download/:key", ctx => {
      let store = ctx.require(@blob.blob_store_key)
      let key = "archive/" + ctx.param("key").unwrap_or("")
      let meta = match store.head(key~) {
        Some(m) => m
        None => raise @core.HttpError::not_found("not found")
      }
      match ctx.request().header("range") {
        Some(hdr) =>
          match @http.parse_byte_range(hdr, meta.size) {
            @http.RangeResult::Unsatisfiable =>
              ctx.stream_file_response(
                stream=None,
                total_size=meta.size,
                content_type=meta.content_type,
                etag?=meta.etag,
                unsatisfiable=true,
              )
            @http.RangeResult::Single(r) =>
              match store.get_stream(key~, range=r) {
                Some((_, s)) =>
                  ctx.stream_file_response(
                    stream=Some(s),
                    total_size=meta.size,
                    content_type=meta.content_type,
                    filename="data.bin",
                    etag?=meta.etag,
                    range=r,
                  )
                None => raise @core.HttpError::not_found("not found")
              }
            _ =>
              match store.get_stream(key~) {
                Some((_, s)) =>
                  ctx.stream_file_response(
                    stream=Some(s),
                    total_size=meta.size,
                    content_type=meta.content_type,
                    etag?=meta.etag,
                  )
                None => raise @core.HttpError::not_found("not found")
              }
          }
        None =>
          match store.get_stream(key~) {
            Some((_, s)) =>
              ctx.stream_file_response(
                stream=Some(s),
                total_size=meta.size,
                content_type=meta.content_type,
                etag?=meta.etag,
              )
            None => raise @core.HttpError::not_found("not found")
          }
      }
    })

  // 206 Partial Content
  let h206 = @http.Headers::Headers()
  h206.set("range", "bytes=0-9")
  let r206 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/download/data.bin",
      headers=h206,
    ),
  )
  assert_eq(r206.status, 206)
  assert_eq(r206.headers.get("content-range"), Some("bytes 0-9/160000"))
  assert_eq(r206.headers.get("accept-ranges"), Some("bytes"))
  assert_eq(r206.headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(r206.body.read_all_bytes(), big[0:10].to_owned())

  // 416 Range Not Satisfiable
  let h416 = @http.Headers::Headers()
  h416.set("range", "bytes=999999-")
  let r416 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/download/data.bin",
      headers=h416,
    ),
  )
  assert_eq(r416.status, 416)
  assert_eq(r416.headers.get("content-range"), Some("bytes */160000"))

  // 304 Not Modified via ETag
  let h304 = @http.Headers::Headers()
  h304.set("if-none-match", put_meta.etag.unwrap_or(""))
  let r304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/download/data.bin",
      headers=h304,
    ),
  )
  assert_eq(r304.status, 304)
}

///|
async test "BlobRegistry routes historical records by instance_id across default instance switches" {
  let local_store = @blob.MemoryBlobStore::MemoryBlobStore()
  let archive_store = @blob.MemoryBlobStore::MemoryBlobStore()
  let registry = @blob.BlobRegistry::BlobRegistry()
    .register(instance_id="local-default", local_store as &@blob.BlobStore)
    .register(instance_id="s3-archive", archive_store as &@blob.BlobStore)

  assert_eq(registry.len(), 2)
  assert_eq(registry.default_instance_id(), Some("local-default"))
  assert_eq(registry.list_instances(), ["local-default", "s3-archive"])

  // Upload old file to initial default ("local-default")
  registry.put(key="old/a.txt", content_type="text/plain", data=b"from-local")

  // Switch default to "s3-archive"
  registry.set_default("s3-archive")
  assert_eq(registry.default_instance_id(), Some("s3-archive"))

  // Upload new file via default -> lands in "s3-archive"
  ignore(
    registry.put_stream(
      key="new/b.txt",
      content_type="text/plain",
      stream=@http.ByteStream::from_chunks([b"from-archive"]),
    ),
  )

  // New default sees new/b.txt, NOT old/a.txt
  assert_eq(registry.get(key="old/a.txt"), None)
  assert_eq(
    registry.get(key="new/b.txt"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="text/plain",
        data=b"from-archive",
      ),
    ),
  )

  // Historical record still resolves via stored instance_id="local-default"
  let old_store = registry.resolve(instance_id="local-default")
  assert_eq(
    old_store.get(key="old/a.txt"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="text/plain",
        data=b"from-local",
      ),
    ),
  )
  old_store.delete(key="old/a.txt")
  assert_eq(old_store.get(key="old/a.txt"), None)

  // Unknown instance rejected cleanly
  let bad_default = try {
    registry.set_default("nonexistent")
    false
  } catch {
    @blob.BlobError::StorageFailure(_) => true
    _ => false
  }
  assert_true(bad_default)

  // Unregister default clears default_instance_id
  assert_eq(registry.unregister("s3-archive"), true)
  assert_eq(registry.unregister("s3-archive"), false)
  assert_eq(registry.default_instance_id(), None)
  assert_eq(registry.list_instances(), ["local-default"])
}
