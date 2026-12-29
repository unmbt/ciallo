# ADR-025: 流式对象存储（S3 / Range / 多实例注册表）与双端流式 HTTP 代理运行时

- **状态**：Accepted
- **日期**：2026-12-17
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（v0.5 Round 3 Wave 5：`TASK-11`、`TASK-12`）

## 1. 背景

在文件管理中心、音视频/PDF 在线预览与 HTTP 代理网关等企业级场景中，既有抽象存在以下瓶颈：

1. **`webstd/http` 与 `ciallo/core` 缺少 RFC 9110 `Range` 与逐跳头（Hop-by-Hop）原语**：大文件断点续传与浏览器 `<video>` / PDF 预览需要标准的 `ByteRange` 解析、`206 Partial Content` / `416 Range Not Satisfiable` / `304 Not Modified` 流式响应辅助，而 HTTP 反向代理需要安全剥离 RFC 9110 §7.6.1 逐跳头（含 `Connection` 动态点名字段）；
2. **`@runtime.HttpClient` 与双端适配器缺少通用流式通道**：`NativeHttpClient` 与 `FetchHttpClient` 既往仅对 `text/event-stream` / `application/x-ndjson` 开放流式读取，其余响应均整包缓冲，且 `FetchHttpClient` 对出站 `Body::Stream` 会先调用 `read_all_bytes()` 全量入内存，导致大文件上传/下载 OOM 与背压失效；
3. **`ciallo-blob` 缺少流式读写、S3 兼容驱动与多实例路由**：仅支持整包 `Bytes` 读写，无法直连 S3 / MinIO / OSS / COS / R2 并以固定 64KiB 有界内存流式传输大对象；
4. **`ciallo-data` 与 `ciallo-compress` 缺少字节权重缓存与流式 Inflate**：代理查询缓存需要按字节权重淘汰并内置 `SingleFlight` 的 `WeightedCache[K, V]`，大体积 XLSX/ZIP 解压需要带压缩炸弹防护的有界流式 `InflateStreamDecoder`。

## 2. 决策

### 2.1 `webstd/http` 新增 RFC 9110 `Range` 与 Hop-by-Hop 过滤原语（Tier 0 纯核）

- 新增 `ByteRange { start : Int64, end : Int64 }`（闭区间 `[start, end]`，提供 `length()`、`to_range_header()`、`to_content_range_header(total_size)`）与 `#non_exhaustive` `RangeResult { None, Single(ByteRange), Unsatisfiable }`；
- 新增 `parse_byte_range(header : StringView, total_size : Int64) -> RangeResult`：严格按 RFC 9110 §14.1.2 处理 `bytes=0-499`、`bytes=500-`、`bytes=-500`、超界尾端截断、0 字节或越界返回 `Unsatisfiable`，对非 `bytes` 单位/非法语法/多段范围安全回退 `None`（按完整 `200` 返回）；
- 新增 `filter_hop_by_hop_headers(headers : Headers, extra_strip? : Array[String]) -> Headers`：解析所有 `Connection` 头中的逗号分隔字段名，与 8 个 RFC 9110 标准逐跳头（`connection`、`keep-alive`、`proxy-authenticate`、`proxy-authorization`、`te`、`trailer`、`transfer-encoding`、`upgrade`）及 `extra_strip` 合并剥离，完整保留其余端到端头顺序与多值语义。

### 2.2 `ciallo/runtime` 扩展 `HttpSendOptions` 与 `HttpClient::send_with_options`

- 新增 `HttpSendOptions` 结构体，包含 `follow_redirects : Bool`、`stream_response : Bool`、`total_timeout_ms : Int32?`、`idle_read_timeout_ms : Int32?`、`max_response_bytes : Int64?`、`decompress : Bool`；
- 在 `pub(open) trait HttpClient` 上新增带默认实现的 `async fn send_with_options(Self, @http.Request, HttpSendOptions) -> @http.Response raise RuntimeError = _`，默认按 `options.follow_redirects` 分发至 `self.send(req)` 或 `self.send_no_redirect(req)`，保证既有 `MockHttpClient`、`WasiHttpClient` 及中间件 100% 源码兼容。

### 2.3 `ciallo/core` 新增 `Context::stream_file_response` 与 `Context::etag_matches`

- `Context::etag_matches(self, etag : StringView) -> Bool` 实现 RFC 9110 §13.1.2 `If-None-Match` 弱比较（支持 `*` 与逗号分隔列表）；
- `Context::stream_file_response(self, stream~, total_size~, content_type?, filename?, inline_disposition?, etag?, cache_control?, range?, unsatisfiable?) -> @http.Response`：
  - 按 RFC 9110 §13.2.2 优先检查 `GET`/`HEAD` 的 `If-None-Match`，命中即取消未消费流并返回 `304 Not Modified`；
  - `unsatisfiable=true` 取消流并返回 `416 Range Not Satisfiable` + `Content-Range: bytes */<total_size>`；
  - `range=Some(r)` 返回 `206 Partial Content` + `Content-Range` + 精确分片 `Content-Length`；
  - 统一附加 `Accept-Ranges: bytes`、`X-Content-Type-Options: nosniff` 与经 RFC 5987 编码的安全 `Content-Disposition`（`inline` / `attachment`），并对 `HEAD` 请求自动取消流且仅返回头。

### 2.4 `ciallo-blob` 流式扩展、纯 MoonBit S3 SigV4 驱动与 `BlobRegistry`

- 扩展 `BlobStore`（通过默认方法保持既有实现兼容），提供 `head`、`put_stream`、`get_stream(key~, range?)`（均使用有界 64KiB 分块）；
- 新增纯 MoonBit `S3BlobStore`：基于 `webstd/crypto`（SHA-256 / HMAC-SHA256）实现 AWS SigV4（流式上传采用 `UNSIGNED-PAYLOAD`），仅依赖 `@runtime.HttpClient` 与 `HttpSendOptions(stream_response=true)`，兼容 AWS S3 / MinIO / 阿里云 OSS / 腾讯云 COS / Cloudflare R2，全三端运行且绝不反向依赖任何适配器；
- 新增 `BlobRegistry` 支持多命名 `&BlobStore` 实例注册与默认实例切换。

### 2.5 双端适配器全链路流式 `send_with_options`

- **`NativeHttpClient`（`packages/adapter-native`）**：
  - 出站 `Body::Stream` 逐块直写底层 `ClientConnection`，不整包缓冲；
  - `stream_response=true` 时（非无体响应）直接将上游响应包装为 `ByteStream::with_cleanup`（64KiB 有界块读、全程追踪单调剩余 `total_timeout_ms` 与单次读 `idle_read_timeout_ms`、严格校验 `max_response_bytes`，读至 EOF 归还 Keep-Alive 连接池，提前取消/超时/超限立即关闭底层连接）；
  - `decompress=false` 时自动透传 `Accept-Encoding: identity`（若调用方未显式设置）以保持上游原始字节流。
- **`FetchHttpClient`（`packages/adapter-js`）**：
  - 出站 `Body::Stream` 通过 Web `ReadableStream` + `duplex: "half"` 桥接给 `fetch`，绝不调用 `read_all_bytes()` 全量入内存；
  - `stream_response=true` 时将 `resp.body` 桥接为 `ByteStream::with_cleanup`，强制执行 `total_timeout_ms`、`idle_read_timeout_ms` 与 `max_response_bytes`，提前取消或报错时同步调用 `reader.cancel()` 与 `AbortController.abort()` 立即中止上游连接。

### 2.6 `WeightedCache[K, V]` 与 `InflateStreamDecoder`

- `packages/data-core` 新增按字节权重淘汰的 LRU `WeightedCache[K, V]`，内置 `SingleFlight` 合并并发回源且失败不缓存；
- `packages/kit-compress/codec` 新增分块流式 `InflateStreamDecoder`（`push` / `finish`），内建 `max_output_bytes` 与 `max_ratio` 压缩炸弹防护。

## 3. 后果与约束

- **严格单向 DAG**：`webstd/http`（Tier 0）零 `core/async` 依赖；`ciallo/core` 零 `kit-blob` 依赖；`kit-blob` 仅依赖 `@runtime.HttpClient` 零适配器依赖；
- **全目标兼容**：Tier 0/1 契约与单测覆盖 `native`、`js`（Node.js + Bun）、`wasm`（及 `webstd` 的 `wasm-gc`）；双端适配器流式集成测试覆盖真实本地服务器大流上传/下载、早退取消清理、空闲读超时与载荷上限拒止。
