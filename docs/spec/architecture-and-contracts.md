# Workspace 拓扑与 AI-Native `declare` 接口契约

## 1. 多模块 Workspace（`moon.work`）拓扑与包分层架构

仓库采用 **MoonBit `moon.work` 多模块 Workspace + `unmbt/moonset` 发版治理**（见 [ADR-005](../decisions/005-workspace-multi-module-and-moonset-release.md)、[ADR-010](../decisions/010-phase0-precheck-resolutions.md) ~ [ADR-012](../decisions/012-int32-nullable-cancel-safety-and-v01-slimming.md)），严格保持自底向上有向无环（DAG）单向依赖与三级依赖治理（Tier 0/1/2）：

- **`packages/webstd`（`unmbt/webstd` · Tier 0）**：完全独立发版的 **WinterTC / ECMA-429 Web 标准纯核模块**（生产代码零外部依赖、零 `core/async*` 依赖、全四目标，内置一等公民结构化 `Cookie`（`max_age : Int64?`，防 CRLF 头注入）、`status_reason`、`UrlError`、`StreamError`、四目标纯同步 `SseDecoder`/`NdjsonDecoder` 与强类型流事件 `TypedSseEvent[T]`；异步流测试通过 `moon.pkg` `#cfg` 仅在三目标运行），供 ciallo 及整个 MoonBit 社区复用；
- **`packages/ciallo`（`unmbt/ciallo` · Tier 1）**：ciallo 框架主模块，依赖 `unmbt/webstd` 并在根门面 `exports.mbt` 通过 `pub using` 重导出常用 `@webstd` 原语，内建 9 阶段管线（路由匹配严格锚定在阶段 1 `Request` 与阶段 2 `Parse` 之间，组装期可变、首次 `fetch` 拍平冻结）、词法注册快照作用域与 `use_plugin` 深拷贝六项合并法则、统一组装期受检错误 `AppBuildError`、强类型 `ContextKey[T]`（支持定义期绑定缺失状态码）、`EnvBuilder` + 纯只读 `Env`、`*_typed` / `*_sse_typed` / `*_ndjson_typed` 强类型路由（配套 `RouteOptions::with_query` / `with_params` 锚点糖与 Query 缓存复用）、`NoContent`（`204`）哨兵、一等公民 `Nullable[T]`（打通 `PATCH` 三态）与 `Base64Bytes`、防递归爆栈 `SchemaRef`、`Int64String` 字符串契约、`contains_dynamic_or_sensitive` + `schema_id` O(1) 双轨脱敏、手写 RFC 9457 `ProblemDetails`（顶层扩展扁平化 + `HttpError` `#callsite` 源码定位）、统一 `Page[T]`/`CursorPage[T]`、OpenAPI 3.1（`ResponseKind` + `x-ciallo-eden`）+ 可离线 Scalar UI、有界队列取消安全 SSE 心跳、W3C `traceparent` 与 `Lifecycle` / `CapabilityBundle` 协议；
- **`packages/adapter-native`（`unmbt/ciallo-native` · Tier 1）** 与 **`packages/adapter-js`（`unmbt/ciallo-js` · Tier 1）**：按部署平台物理拆分的独立适配器模块，彻底隔离 `core/async/http` + `core/async/signal`（纯 `native` 目标：1:1 零重解析 `Cookie` 桥接、`install_signal_handlers` 开关、`idle_conns` Keep-Alive 空闲连接毫秒级唤醒 + 子协程独立超时优雅排空、早退未读 Body 强制断连防 DoS、UTF-8 精确 `Content-Length` 与 `public_origin`/`trust_proxy` URL 补全）与 `core/async/js_async`（FFI 边界统一使用 `FixedArray` / `Bytes` 规避 `Array` 弃用告警，配合部署入口 `pkgtype(kind: "foreign_library")` + `#export_name("fetch")` + 2 行 `worker.mjs` 薄胶水）；
- **`packages/gen`（`unmbt/ciallo-gen` · Tier 2）** 与 **`packages/testing`（`unmbt/ciallo-testing` · Tier 1）**：`v0.1` 随主线落地的统一构建期代码生成器（编译 `wasm` 经标准库 `core/async/fs` + `core/env` 在 `moonrun` / `moonx` 下跨平台免安装执行，仓库内部与外部下游采用同名双模 `rule` + `dev_build`：`#ciallo.schema` 严格识别 `moon fmt`/`moon fix` 规范拼写 `Int32`/`UInt32`/`T?` 并委托 `@schema.schema_ref_of` 消解类型，遇旧写法 `Int`/`UInt`/`Option[T]` 输出行号诊断 + 消费 `openapi.json` 的 `ciallo-eden` MoonBit/TypeScript 双端 RPC SDK；`wire` 编译期 DI 与 `#orm.*`/`migrate` 在 `v0.2` 扩展）与测试工具包（流式 `TestClient` + `sync_openapi` 快照防漂移 + Cookie Jar/Bearer 注入 + Mock 套件）；
- **`packages/{data-core,orm,migrate,redis}`（`v0.2` 全栈数据闭环，详见 [ADR-006](../decisions/006-data-suite-orm-redis-mongodb.md)、[ADR-009](../decisions/009-phased-release-cadence-v01-v03-and-incubation.md) ~ [ADR-012](../decisions/012-int32-nullable-cancel-safety-and-v01-slimming.md) 与 [data-suite-contracts.md](data-suite-contracts.md)）**：聚焦 PostgreSQL + SQLite/D1 ORM（纯核 + 独立驱动桥接包）、`ciallo-migrate` 迁移工具、纯独立 `ciallo-redis`（无状态纯值 `RedisKey[K, V]`，`SingleFlight` 下沉 `RedisClient`；Web 桥接拆为 `ciallo-redis-plugin`）、ORM 事务回滚测试，以及后移至此阶段的 `ciallo-gen wire` 编译期 DI 与动态稀疏投影 `FieldMask`，**绝不反向污染 `unmbt/webstd` 与 `unmbt/ciallo`**；
- **`packages/{kit-*,mcp,adapter-wasi}`（`v0.3` 企业级工具箱与 AI-Native 生态，详见 [ADR-008](../decisions/008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md) 与 [ADR-014](../decisions/014-mcp-stdio-server-and-stderr-logging.md)）**：按需 Tree-shake 微包集群（`config`/`problem`/`log`（含同步 `StderrSink`）/`id`/`security`/`resilience`/`actuator`/`otel`/`queue`，分页契约 `Page[T]`/`CursorPage[T]` 已前置统一在 `unmbt/ciallo/schema`）与路由即 MCP Server 适配器 `unmbt/ciallo-mcp`（根包三目标零 `stdio`/`signal` 纯协议核 + `packages/mcp/stdio` 生产级 Stdio 子包）；`unmbt/ciallo-mongo` 与 MySQL 方言归入独立孵化轨道；
- **`examples/*`**：全部标记 `private = true`，统一由 `moon.work` 纳入类型检查与测试，并由 `moonset` 自动跳过发版；所有公开模块发版均配套包级 **`SKILL.md`**。

```text
ciallo/                               # [Workspace Root] moon.work + .changeset/config.json (默认分支 master)
├── AGENTS.md                         # 智能体工程总纲与 MoonBit v1.0.0-rc1+ 语法红线
├── README.mbt.md                     # Workspace 双语总览（+ 软链接 README.md）
├── .gitattributes                    # * text=auto eol=lf
├── .gitignore                        # 忽略 _build/、target/、.mooncakes/
├── moon.work                         # MoonBit Workspace 成员声明
├── .changeset/
│   ├── config.json                   # unmbt/moonset 多模块发版治理配置 (baseBranch: "master")
│   └── README.md                     # Changeset 撰写指南
├── docs/
│   ├── README.md                     # 文档总览、状态标记与已实证基线
│   ├── sdd.md                        # SDD 规约、追踪关系与不可变原则
│   ├── references.md                 # WinterTC / Hono / h3 / ElysiaJS / Spring / GoFrame 调研剖析与全景设计
│   ├── decisions/                    # ADR 架构决策记录（001 ~ 014）
│   └── spec/                         # SDD 活规格文档
├── packages/
│   ├── webstd/                       # [Module 1 · 独立发版 · 四目标纯核 · Tier 0] name = "unmbt/webstd" (+ SKILL.md)
│   │   ├── moon.mod                  # 零外部依赖，supported_targets = "+native+js+wasm+wasm-gc"
│   │   ├── moon.pkg                  # 根门面配置
│   │   ├── SKILL.md                  # 面向 AI Agent (mooncakes.io) 的包级技能说明
│   │   ├── exports.mbt               # pub using 重导出 @url 与 @http（含 Cookie / status_reason / SseDecoder / StreamError）
│   │   ├── url/                      # [Layer 0A] Url / UrlError / RFC 3986 path 编解码 / WHATWG query 编解码
│   │   │   ├── moon.pkg
│   │   │   ├── url.mbt
│   │   │   └── url_test.mbt
│   │   └── http/                     # [Layer 0B] Method / status_reason / Headers / 结构化 Cookie / Body / StreamError / SseDecoder / Request / Response
│   │       ├── moon.pkg              # #cfg(not(target="wasm-gc")) 仅对 test 导入 core/async
│   │       ├── method.mbt
│   │       ├── status.mbt
│   │       ├── headers.mbt
│   │       ├── cookie.mbt
│   │       ├── body.mbt
│   │       ├── sse.mbt
│   │       ├── request.mbt
│   │       ├── response.mbt
│   │       ├── http_test.mbt         # 四目标同步单测（含 Cookie 往返、SseDecoder / NdjsonDecoder 增量切片）
│   │       └── stream_async_test.mbt # 仅 native/js/wasm 异步流拉取测试
│   ├── ciallo/                       # [Module 2 · 主框架 · Tier 1] name = "unmbt/ciallo" (+ SKILL.md)
│   │   ├── moon.mod                  # import { "unmbt/webstd@0.5.0" }
│   │   ├── moon.pkg                  # 根门面配置（supported_targets = "-all+native+js+wasm"）
│   │   ├── SKILL.md
│   │   ├── exports.mbt               # pub using 重导出 @webstd + @router + @schema + @openapi + @runtime + @core
│   │   ├── router/                   # [Layer 1A · 四目标纯核] Radix/Trie 路由、分段后解码防 %2F 穿越与 404/405 仲裁
│   │   ├── schema/                   # [Layer 1B · 四目标纯核] Nullable[T] / Base64Bytes / SchemaRef / SchemaNode(含 Empty/Int64String/Record) / NoContent / Page & CursorPage
│   │   ├── openapi/                  # [Layer 1C · 四目标纯核] OpenApiError / ResponseKind / OperationSpec(operation_id) / OpenAPI 3.1(#/components/schemas/ + x-ciallo-eden) / Scalar UI
│   │   ├── runtime/                  # [Layer 2A · 三目标] ContextKey[T](含 missing_status) / EnvBuilder & 只读 Env / wait_until / Lifecycle / HealthCheck / TraceContext / KvStore / HttpClient / Clock
│   │   └── core/                     # [Layer 2B · 三目标] AppBuildError / App(*_typed & *_sse_typed, 首次 fetch 冻结) / Context / 9阶段管线 / 有界队列 SSE 心跳 / 手写 RFC 9457 ProblemDetails
│   ├── adapter-native/               # [Module 3 · Native 适配器 · Tier 1] name = "unmbt/ciallo-native" (+ SKILL.md)
│   │   ├── moon.mod                  # import { "unmbt/webstd@0.5.0", "unmbt/ciallo@0.5.0" }
│   │   ├── moon.pkg                  # supported_targets = "-all+native"（含 core/async/signal）
│   │   ├── server.mbt                # Server::accept + idle_conns + 子协程有界排空 + 早退未读 Body 断连 + UTF-8 Content-Length + 1:1 Cookie 桥接
│   │   └── native_test.mbt
│   ├── adapter-js/                   # [Module 4 · JS/Edge 适配器 · Tier 1] name = "unmbt/ciallo-js" (+ SKILL.md)
│   │   ├── moon.mod                  # import { "unmbt/webstd@0.5.0", "unmbt/ciallo@0.5.0" }
│   │   ├── moon.pkg                  # supported_targets = "-all+js"（extern "js" 仅用 FixedArray / Bytes 禁 Array）
│   │   ├── fetch_bridge.mbt          # Web Fetch / CF Workers / 结构化 Set-Cookie / SSE ReadableStream / waitUntil
│   │   └── js_test.mbt               # 基于 Node 18+ 原生全局 Request/Response/ReadableStream 测试
│   ├── gen/                          # [Module 5 · 统一构建期代码生成器 · Tier 2] name = "unmbt/ciallo-gen" (+ SKILL.md)
│   │   ├── moon.mod                  # 支持 wasm(供 moonx 跨平台运行) + native，基于 core/async/fs + core/env + moonbitlang/parser
│   │   ├── cmd/ciallo-gen/           # pkgtype(kind: "executable")，v0.1 提供 schema(严格规范拼写) + eden；v0.2 增 wire / orm / migrate
│   │   └── ...
│   └── testing/                      # [Module 6 · 研发与测试工具包 · Tier 1] name = "unmbt/ciallo-testing" (+ SKILL.md)
│       ├── moon.mod                  # import { "unmbt/webstd@0.5.0", "unmbt/ciallo@0.5.0" }
│       ├── test_client.mbt           # 流式 TestClient + sync_openapi 契约导出防漂移 + Cookie Jar + Bearer 注入 (v0.2 增 DB 事务回滚)
│       └── testing_test.mbt
└── examples/                         # [私有验证模块 · private = true · moonset 跳过发版]
    ├── shared-api/                   # name = "unmbt/ciallo-example-shared", private = true（自举双模 rule 实时验证 ciallo-gen）
    │   ├── moon.mod
    │   ├── moon.pkg
    │   ├── dto.mbt
    │   ├── dto.schema.gen.mbt
    │   ├── api.mbt
    │   └── api_test.mbt
    ├── native-server/                # name = "unmbt/ciallo-example-native", private = true
    │   ├── moon.mod
    │   ├── moon.pkg                  # pkgtype(kind: "executable")
    │   └── main.mbt
    └── cf-worker/                    # name = "unmbt/ciallo-example-worker", private = true
        ├── moon.mod
        ├── moon.pkg                  # pkgtype(kind: "foreign_library") + link.js.format = "esm"
        ├── worker.mbt                # #export_name("fetch")
        └── worker.mjs                # 2 行标准 ESM 薄胶水：export default { fetch }
```

## 2. `moon.work`、`.changeset/config.json`、`moon.mod` 与 `moon.pkg` 配置基线

### 2.1 根工作区 `moon.work`

```moonbit
members = [
  "./packages/webstd",
  "./packages/ciallo",
  "./packages/adapter-native",
  "./packages/adapter-js",
  "./packages/gen",
  "./packages/testing",
  "./packages/data-core",
  "./packages/orm",
  "./packages/migrate",
  "./packages/driver-d1",
  "./packages/driver-pg",
  "./packages/driver-mysql",
  "./packages/driver-sqlite",
  "./packages/redis",
  "./packages/redis-plugin",
  "./packages/kit-id",
  "./packages/kit-config",
  "./packages/kit-problem",
  "./packages/kit-log",
  "./packages/kit-security",
  "./packages/kit-resilience",
  "./packages/kit-actuator",
  "./packages/kit-otel",
  "./packages/kit-queue",
  "./packages/kit-queue-redis",
  "./packages/kit-queue-outbox",
  "./packages/kit-static",
  "./packages/kit-static-cf",
  "./packages/kit-blob",
  "./packages/kit-compress",
  "./packages/mcp",
  "./packages/adapter-wasi",
  "./packages/ssr",
  "./packages/ssr-wintertc",
  "./packages/ssr-rabbita",
  "./packages/ssr-qjs",
  "./examples/shared-api",
  "./examples/native-server",
  "./examples/cf-worker",
  "./examples/fullstack-rabbita",
  "./examples/fullstack-ssr",
  "./examples/enterprise-fullstack",
]
```

> 注：独立工作区重型原生 V8 SSR 引擎 `packages/ssr-v8`（`unmbt/ciallo-ssr-v8`，见 [ADR-029](../decisions/029-v8-ssr-engine-and-wintertc-shared-layer.md)）拥有独立 `packages/ssr-v8/moon.work` 与专用三平台 CI，不放入根 `moon.work` 成员列表，从而避免根工作区无 V8 环境下的链接负担；与根工作区 35 个公开模块合计 **36 个公开模块**。

### 2.2 `unmbt/moonset` 发版治理配置（`.changeset/config.json`）

```json
{
  "schemaVersion": 1,
  "baseBranch": "master",
  "access": "public",
  "updateInternalDependencies": "patch",
  "updateInternalDependents": "out-of-range",
  "linked": [],
  "privatePackages": {
    "version": false,
    "tag": false,
    "publish": false
  },
  "changelog": {
    "generator": "github",
    "options": {
      "repo": "unmbt/ciallo",
      "disableThanks": false
    }
  },
  "tag": {
    "create": true,
    "afterPublish": true,
    "format": "auto",
    "push": false
  },
  "publisher": {
    "kind": "moon",
    "registry": "default",
    "dryRunFirst": true
  }
}
```

> **版本策略说明**：默认分支确认为 `master`。在 `v0.5.0` 完成基线收口后，`.changeset/config.json` 将 `"linked"` 清空为 `[]`，35 个根工作区公开包按真实 semver 独立演进（内部依赖变更由 `moonset version` 自动按拓扑同步），消除稳定底层包因边缘包修复产生的版本号跳跃；独立工作区公开包 `unmbt/ciallo-ssr-v8` 禁止写入根 `.changeset/*.md`（由 `scripts/lint-workflows.mbtx` 强制校验，并由 `scripts/sync-standalone-versions.mbtx` 同步依赖后独立发版）；`examples/*` 因声明 `private = true` 被 `privatePackages` 自动排除于发版之外（禁止对 `examples/*` 手工裸跑 `moon publish`）。

### 2.3 各模块 `moon.mod` 基线（三级依赖治理：Tier 0/1 零外部运行时依赖）

* **`packages/webstd/moon.mod`（独立 Web 标准模块 · Tier 0，零任何外部依赖）**：
  ```moonbit
  name = "unmbt/webstd"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["web", "http", "url", "fetch", "wintertc", "standard"]
  description = "Pure, zero-dependency WinterTC (ECMA-429) Web Standards primitives (Request, Response, Headers, URL, Cookie, Body, SSE/NDJSON) for MoonBit across all four targets"
  preferred_target = "native"
  supported_targets = "+native+js+wasm+wasm-gc"
  ```
* **`packages/ciallo/moon.mod`（主框架模块 · Tier 1，模块声明四目标并集，根包及异步子包声明三目标子集）**：
  ```moonbit
  name = "unmbt/ciallo"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["web", "framework", "router", "openapi", "serverless", "wintertc"]
  description = "Cross-runtime MoonBit web framework with explicit 9-stage lifecycle, scoped encapsulation, typed routes, schema normalization, and OpenAPI 3.1"
  preferred_target = "native"
  supported_targets = "+native+js+wasm+wasm-gc"

  import {
    "unmbt/webstd@0.5.0",
    "unmbt/ciallo-id@0.5.0",
  }
  ```
* **`packages/adapter-native/moon.mod`（Native 服务器适配器 · Tier 1，纯 `native` 支持 `core/async/signal`）**：
  ```moonbit
  name = "unmbt/ciallo-native"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["web", "http", "server", "native", "ciallo"]
  description = "Native HTTP server adapter for unmbt/ciallo built on stdlib moonbitlang/core/async/http and signal graceful drain"
  preferred_target = "native"
  supported_targets = "-all+native"

  import {
    "unmbt/webstd@0.5.0",
    "unmbt/ciallo@0.5.0",
  }
  ```
* **`packages/adapter-js/moon.mod`（JS / Edge Fetch 适配器 · Tier 1）**：
  ```moonbit
  name = "unmbt/ciallo-js"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["web", "workers", "cloudflare", "edge", "fetch", "ciallo"]
  description = "JavaScript & Edge Web Fetch adapter (Cloudflare Workers, Vercel Edge, Deno, Bun, Node) for unmbt/ciallo"
  preferred_target = "js"
  supported_targets = "-all+js"

  import {
    "unmbt/webstd@0.5.0",
    "unmbt/ciallo@0.5.0",
  }
  ```
* **`packages/gen/moon.mod`（统一构建期代码生成器 · Tier 2，编译支持 `wasm` 供 `moonx` 跨平台免安装执行）**：
  ```moonbit
  name = "unmbt/ciallo-gen"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["codegen", "openapi", "rpc", "di", "ciallo"]
  description = "Compile-time code generator for unmbt/ciallo (#ciallo.schema, DI wire, OpenAPI-driven Eden MoonBit/TS SDK, and v0.2 ORM/Migrate)"
  preferred_target = "wasm"
  supported_targets = "-all+wasm+native"

  import {
    // 文件 I/O 与参数读取直接使用标准库 core/async/fs + core/env（已实证原生支持 wasm moonrun）
    // Tier 2 允许引入官方维护解析库（具体版本号在 Phase 5 落盘时由 moon add 锁定）
    "moonbitlang/parser@...",
  }
  ```
* **`packages/testing/moon.mod`（研发与测试工具包 · Tier 1）**：
  ```moonbit
  name = "unmbt/ciallo-testing"
  version = "0.5.0"
  readme = "README.mbt.md"
  repository = "https://github.com/unmbt/ciallo"
  license = "MIT"
  keywords = ["testing", "http", "mock", "ciallo"]
  description = "In-memory fluent TestClient, Cookie Jar, mocks, and (v0.2) ORM rollback test helpers for unmbt/ciallo"
  preferred_target = "native"
  supported_targets = "-all+native+js+wasm"

  import {
    "unmbt/webstd@0.5.0",
    "unmbt/ciallo@0.5.0",
  }
  ```
* **`examples/shared-api/moon.mod`（私有示例模块 · 零割裂双模 `rule` 自举基线）**：
  ```moonbit
  name = "unmbt/ciallo-example-shared"
  version = "0.1.0"
  private = true

  import {
    "unmbt/webstd@0.5.0",
    "unmbt/ciallo@0.5.0",
    "unmbt/ciallo-data@0.5.0",
    "unmbt/ciallo-orm@0.5.0",
    "unmbt/ciallo-testing@0.5.0",
  }

  // 仓库内部自举（dogfooding）：使用 moonrun 直接执行工作区已编译的 ciallo-gen.wasm，避免嵌套调用 `moon run` 与父进程争抢根 _build/.moon-lock；
  // 外部用户只需在自己的 moon.mod 将 command 替换为 "moonx unmbt/ciallo-gen/cmd/ciallo-gen@0.5.0 schema $input -o $output"，业务 moon.pkg 一字不差！
  rule(
    name: "ciallo_schema",
    command: "moonrun ../../_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm schema $input -o $output",
  )
  ```

### 2.4 关键子包 `moon.pkg` 基线（严格守护 `[0029] unused_package` 按阶段按需导入）

> **Phase 0 `[0029] unused_package` 铁律（见 [ADR-011](../decisions/011-v1-rc1-alignment-and-contract-hardening.md)）**：绝不在全局关闭 `-unused_package`。在 Phase 0 仅落盘 `declare` 契约桩时，`moon.pkg` **只导入公开签名实际引用的包**（`Json`、`ToJson`、`FromJson` 已内置于 `prelude`，桩阶段无需导入 `moonbitlang/core/json`）；进入 Phase 1–4 编写函数体实现时，再按需补入 `@std_http`、`@io`、`@signal`、`@socket`、`@utf8` 等实现级依赖。

* **`packages/webstd/url/moon.pkg` 与 `packages/ciallo/{router,schema,openapi}/moon.pkg`（零异步纯内核）**：
  * 严禁导入任何 `moonbitlang/core/async*` 包；
  * 省略 `supported_targets`（默认全四目标支持：`native`、`js`、`wasm`、`wasm-gc`）；其中 `packages/ciallo/schema/moon.pkg` 在 Phase 2 实现 `Base64Bytes` 时按需导入标准库纯核 `"moonbitlang/core/encoding/base64"`。
* **`packages/webstd/http/moon.pkg`（生产零 `core/async` 四目标纯核 + 条件三目标异步流测试）**：
  ```moonbit
  import {
    "unmbt/webstd/url",
  }

  #cfg(not(target = "wasm-gc"))
  import {
    "moonbitlang/core/async",
  } for "test"

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async",
    ],
    targets: {
      "stream_async_test.mbt": [ "native", "js", "wasm" ],
    },
  )
  ```
* **`packages/ciallo/runtime/moon.pkg`（三目标异步能力抽象）**：
  ```moonbit
  import {
    "unmbt/webstd/http",
    // Phase 3 实现时按需补入 "moonbitlang/core/async"
  }

  supported_targets = "-all+native+js+wasm"

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async",
    ],
  )
  ```
* **`packages/ciallo/core/moon.pkg`（三目标 ciallo 应用引擎）**：
  ```moonbit
  import {
    "unmbt/webstd/http",
    "unmbt/ciallo/openapi",
    "unmbt/ciallo/router",
    "unmbt/ciallo/runtime",
    "unmbt/ciallo/schema",
    // Phase 3 实现时按需补入 "moonbitlang/core/async", "unmbt/webstd/url"
  }

  supported_targets = "-all+native+js+wasm"

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async",
    ],
  )
  ```
* **`packages/adapter-native/moon.pkg`（纯 Native 服务器适配器，Phase 4 完整实现态）**：
  ```moonbit
  import {
    // Phase 0 declare 桩阶段仅需保留 "@core" 与 "@runtime"；Phase 4 实现时补齐以下标准库异步包：
    "moonbitlang/core/async",
    "moonbitlang/core/async/http" @std_http,
    "moonbitlang/core/async/io",
    "moonbitlang/core/async/signal",
    "moonbitlang/core/async/socket",
    "unmbt/webstd/http",
    "unmbt/ciallo/core",
    "unmbt/ciallo/runtime",
  }

  supported_targets = "-all+native"

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async",
      "moonbitlang/core/async/http",
      "moonbitlang/core/async/io",
      "moonbitlang/core/async/signal",
      "moonbitlang/core/async/socket",
    ],
  )
  ```
* **`packages/adapter-js/moon.pkg`（JS / Cloudflare Workers / Edge 适配器，保持普通 `library`）**：
  ```moonbit
  import {
    // Phase 0 declare 桩阶段仅需保留 "@js_async"、"@core" 与 "@runtime"；Phase 4 实现时补齐其余包：
    "moonbitlang/core/async",
    "moonbitlang/core/async/io",
    "moonbitlang/core/async/js_async",
    "moonbitlang/core/encoding/utf8",
    "unmbt/webstd/http",
    "unmbt/ciallo/core",
    "unmbt/ciallo/runtime",
  }

  supported_targets = "-all+js"

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async",
      "moonbitlang/core/async/io",
      "moonbitlang/core/async/js_async",
    ],
  )
  ```
* **`examples/cf-worker/moon.pkg` + `worker.mbt` + `worker.mjs`（Cloudflare Workers / Edge 部署入口标准模板）**：
  ```moonbit
  // examples/cf-worker/moon.pkg（注意：严禁使用已废弃的 link.js.exports，改用源码 #export_name）
  import {
    "moonbitlang/core/async/js_async",
    "unmbt/ciallo-js",
    "unmbt/ciallo-example-shared" @shared,
  }

  supported_targets = "-all+js"
  pkgtype(kind: "foreign_library")

  options(
    "allow-experimental-packages": [
      "moonbitlang/core/async/js_async",
    ],
    link: {
      "js": {
        "format": "esm",
      },
    },
  )
  ```
  ```moonbit
  // examples/cf-worker/worker.mbt
  let handler : (@ciallo_js.JsRequest, @ciallo_js.JsEnv, @ciallo_js.JsExecutionContext) -> @js_async.Promise[@ciallo_js.JsResponse] =
    @ciallo_js.to_fetch_handler(try! @shared.build_app())

  #export_name("fetch")
  pub fn worker_fetch(
    req : @ciallo_js.JsRequest,
    env : @ciallo_js.JsEnv,
    ctx : @ciallo_js.JsExecutionContext,
  ) -> @js_async.Promise[@ciallo_js.JsResponse] {
    handler(req, env, ctx)
  }
  ```
  ```js
  // examples/cf-worker/worker.mjs（2 行标准 WinterTC / Workers 入口薄胶水）
  import { fetch } from "../../_build/js/release/build/unmbt/ciallo-example-worker/ciallo-example-worker.js";
  export default { fetch };
  ```

## 3. AI-Native `declare` 核心接口契约

在 Phase 0 落盘以下 `declare` 契约（对齐 `moon fmt` 与 `.mbti` 规范名：状态码、索引、端口、分页页码及毫秒级超时统一使用 **`Int32`**（以及无符号 **`UInt32`**），严禁写 `Int`/`UInt` 触发 `moon fmt --check` 差异；字节长度、`Cookie.max_age` 与真实微秒/毫秒时间戳统一使用 `Int64`；可演进公开枚举统一标注 `#non_exhaustive`；公开类型需支持点号调用已派生/实现的 Trait 方法时显式补充 `pub extend Type with Trait::{...}` 以满足 `[0078] implicit_impl_as_method`）：
- **Phase 0 门禁校验（含 `mooninfo v1.0.0-rc1` 构造器规避准则）**：
  - 实测 `mooninfo v1.0.0-rc1` 对未实现的 `declare pub fn Type::Type(...)` 构造器会触发内部断言异常（`mooninfo.ml Assertion failed`），因此 Phase 0 契约桩中**所有 `Type::Type` 同名构造器统一写为 `pub fn Type::Type(...) -> Type { ... }`（内置 `todo` 占位），其余函数与 `impl` 保持 `declare`**；同时手写 `ToJson` 的类型在实现阶段再配 `pub extend`；
  - Phase 0 统一执行 `moon check --target all --warn-list "-declaration_unimplemented-todo-unused_value-unused_field-unused_trait_bound-struct_never_constructed" --deny-warn`（**严禁豁免 `[0029] unused_package`、`[0035] reserved_keyword`、`[0078] implicit_impl_as_method`**）并运行 `moon info` 验证全四目标零错误；
- **Phase 1–6 实现验收**：对应模块补齐实现后**彻底移除 `--warn-list` 豁免**，直接执行 `moon check --deny-warn`，借 `[0068] declaration_unimplemented` 与 `[0028] todo` 反向确保所有普通函数与构造器契约 100% 零遗漏。

### 3.1 `unmbt/webstd/url` 与 `unmbt/webstd/http` 接口契约（独立模块 `unmbt/webstd`）

```moonbit
// --- unmbt/webstd/url ---
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror UrlError {
  InvalidUrl(String)
  InvalidPercentEncoding(String)
  NullByteForbidden
}

#derive(Debug, Eq)
pub(all) struct Url {
  scheme : String
  host : String
  path : String
  raw_query : String
}

declare pub fn Url::parse(raw : StringView) -> Url raise UrlError
declare pub fn Url::query_params(self : Url) -> Map[String, Array[String]] raise UrlError
declare pub fn Url::query_first(self : Url, key : StringView) -> String? raise UrlError
/// 严格 RFC 3986 路径单段解码（保留 '+' 原义，严禁在分段前解码 '%2F'，拒绝 '%00' 与非法 UTF-8）
declare pub fn percent_decode(input : StringView) -> String raise UrlError
declare pub fn percent_encode(input : StringView) -> String
/// WHATWG URLSearchParams 查询参数编解码（先将 '+' 换空格再执行 '%XX' UTF-8 解码，拒绝 '%00' 与非法 UTF-8）
declare pub fn decode_query_component(input : StringView) -> String raise UrlError
declare pub fn encode_query_component(input : StringView) -> String

// --- unmbt/webstd/http ---
#derive(Debug, Eq, Hash)
pub(all) enum Method {
  Get
  Head
  Post
  Put
  Patch
  Delete
  Options
  Trace
  Connect
  Custom(String)
}

declare pub fn Method::parse(raw : StringView) -> Method
declare pub fn Method::as_str(self : Method) -> String

/// RFC 9110 标准 HTTP 状态短语（未知状态码回退 ""，供 ciallo-native send_response 零分配调用）
declare pub fn status_reason(code : Int32) -> String

/// 大小写不敏感的多值 HTTP 头集合（保留同键多值顺序）
#derive(Debug, Eq)
pub struct Headers {
  priv entries : Array[(String, String)]
}

pub fn Headers::Headers(entries? : Array[(String, String)]) -> Headers { ... }
declare pub fn Headers::get(self : Headers, name : StringView) -> String?
declare pub fn Headers::get_all(self : Headers, name : StringView) -> Array[String]
/// 对齐 Fetch 标准 Headers.getSetCookie()
declare pub fn Headers::get_set_cookie(self : Headers) -> Array[String]
declare pub fn Headers::has(self : Headers, name : StringView) -> Bool
declare pub fn Headers::set(self : Headers, name : StringView, value : StringView) -> Unit
declare pub fn Headers::append(self : Headers, name : StringView, value : StringView) -> Unit
declare pub fn Headers::remove(self : Headers, name : StringView) -> Unit
declare pub fn Headers::entries(self : Headers) -> Array[(String, String)]
declare pub fn Headers::clone(self : Headers) -> Headers

#derive(Debug, Eq)
pub(all) enum SameSite {
  Lax
  Strict
  None
}

#derive(Debug, Eq)
pub(all) struct CookieOptions {
  path : String?
  domain : String?
  max_age : Int64?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : SameSite?
  partitioned : Bool
}

pub fn CookieOptions::CookieOptions(
  path? : String,
  domain? : String,
  max_age? : Int64,
  expires? : String,
  http_only? : Bool,
  secure? : Bool,
  same_site? : SameSite,
  partitioned? : Bool,
) -> CookieOptions { ... }

/// 一等公民结构化 Cookie（支撑 ciallo-native 1:1 零重解析映射至 @std_http.Cookie，及 ciallo-js append("set-cookie")；序列化与解析严格校验 RFC 9110 Token 字符集、拒绝 \r / \n / ; 注入字符，并落实 RFC 6265bis `__Host-` / `__Secure-` 大小写不敏感前缀安全约束）
#derive(Debug, Eq)
pub(all) struct Cookie {
  name : String
  value : String
  path : String?
  domain : String?
  max_age : Int64?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : SameSite?
  partitioned : Bool
}

pub fn Cookie::Cookie(
  name : String,
  value : String,
  options? : CookieOptions,
) -> Cookie { ... }
declare pub fn Cookie::to_set_cookie_header(self : Cookie) -> String
/// 仅在业务向 Response.headers 手工塞入裸 "set-cookie" 字符串时供 ciallo-native 兜底解析
declare pub fn Cookie::parse_set_cookie(line : StringView) -> Cookie?
declare pub fn parse_cookies(header_value : StringView) -> Map[String, String]
declare pub fn format_set_cookie(name : StringView, value : StringView, options? : CookieOptions) -> String

/// 流式读写与载荷上限标准错误（防断连静默与 OOM）
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror StreamError {
  StreamReadError(String)
  StreamAborted(String)
  PayloadTooLarge(Int64)
  StreamAlreadyConsumed
}

/// 异步流式载荷抽象（语言级 async 协程签名，生产代码零 core/async 依赖，四目标均可编译）
pub struct ByteStream {
  next_chunk : async () -> Bytes? raise
  cancel : (String) -> Unit
}

pub fn ByteStream::ByteStream(
  next_chunk~ : async () -> Bytes? raise,
  cancel? : (String) -> Unit,
) -> ByteStream { ... }
declare pub fn ByteStream::from_chunks(chunks : Array[Bytes]) -> ByteStream

pub(all) enum Body {
  Empty
  Bytes(Bytes)
  Text(String)
  Stream(ByteStream)
}

declare pub async fn Body::read_all_bytes(self : Body, max_bytes? : Int64) -> Bytes raise
declare pub async fn Body::read_all_text(self : Body, max_bytes? : Int64) -> String raise
declare pub fn Body::is_empty(self : Body) -> Bool

pub(all) struct Request {
  meth : Method
  url : @url.Url
  headers : Headers
  body : Body
}

pub fn Request::Request(
  meth~ : Method,
  url~ : StringView,
  headers? : Headers,
  body? : Body,
) -> Request raise @url.UrlError { ... }
declare pub fn Request::header(self : Request, name : StringView) -> String?

/// 一等公民 Server-Sent Events（SSE）结构化事件帧、泛型强类型事件帧与四目标纯同步增量解码器
#derive(Debug, Eq)
pub(all) struct SseEvent {
  id : String?
  event : String?
  data : String
  retry_ms : Int32?
}

pub fn SseEvent::SseEvent(
  data~ : String,
  id? : String,
  event? : String,
  retry_ms? : Int32,
) -> SseEvent { ... }
declare pub fn SseEvent::encode(self : SseEvent) -> Bytes

#derive(Debug, Eq)
pub(all) struct TypedSseEvent[T] {
  id : String?
  event : String?
  data : T
  retry_ms : Int32?
}

pub fn[T] TypedSseEvent::TypedSseEvent(
  data~ : T,
  id? : String,
  event? : String,
  retry_ms? : Int32,
) -> TypedSseEvent[T] { ... }

/// 纯同步增量 SSE 解码状态机（处理跨 chunk 拆包与多字节 UTF-8，四目标全通测试）
declare pub type SseDecoder
pub fn SseDecoder::SseDecoder() -> SseDecoder { ... }
declare pub fn SseDecoder::feed(self : SseDecoder, chunk : BytesView) -> Array[SseEvent]
declare pub fn SseDecoder::finish(self : SseDecoder) -> Array[SseEvent]

/// 纯同步增量 NDJSON 解码状态机（四目标全通测试）
declare pub type NdjsonDecoder
pub fn NdjsonDecoder::NdjsonDecoder() -> NdjsonDecoder { ... }
declare pub fn NdjsonDecoder::feed(self : NdjsonDecoder, chunk : BytesView) -> Array[Json] raise StreamError
declare pub fn NdjsonDecoder::finish(self : NdjsonDecoder) -> Array[Json] raise StreamError

pub(all) struct Response {
  status : Int32
  headers : Headers
  /// 结构化 Set-Cookie 槽位（避免序列化后再反向解析的双重损耗）
  cookies : Array[Cookie]
  body : Body
  /// 双轨脱敏快路径标志：仅由 *_typed 强类型路由或通过 contains_dynamic_or_sensitive / schema_id 核验的 ctx.ok 置为 true
  normalized : Bool
}

pub fn Response::Response(
  status? : Int32,
  headers? : Headers,
  cookies? : Array[Cookie],
  body? : Body,
  normalized? : Bool,
) -> Response { ... }
declare pub fn Response::empty(status? : Int32, headers? : Headers) -> Response
declare pub fn Response::text(text : StringView, status? : Int32, headers? : Headers) -> Response
declare pub fn Response::bytes(data : Bytes, status? : Int32, content_type? : StringView, headers? : Headers) -> Response
declare pub fn Response::json(value : Json, status? : Int32, headers? : Headers) -> Response
declare pub fn Response::redirect(location : StringView, status? : Int32) -> Response
declare pub fn Response::sse(events : ByteStream, status? : Int32, headers? : Headers) -> Response
declare pub fn Response::sse_events(next_event : async () -> SseEvent? raise, status? : Int32, headers? : Headers) -> Response
declare pub fn Response::ndjson(next_item : async () -> Json? raise, status? : Int32, headers? : Headers) -> Response
declare pub fn Response::set_cookie(self : Response, cookie : Cookie) -> Response
declare pub fn Response::with_cookie(
  self : Response,
  name : StringView,
  value : StringView,
  options? : CookieOptions,
) -> Response
```

> **`unmbt/webstd` 根门面 `exports.mbt`**：使用 `pub using @url { type UrlError, type Url, percent_decode, percent_encode, decode_query_component, encode_query_component }` 与 `pub using @http { type Method, status_reason, type Headers, type SameSite, type CookieOptions, type Cookie, parse_cookies, format_set_cookie, type StreamError, type ByteStream, type Body, type Request, type SseEvent, type TypedSseEvent, type SseDecoder, type NdjsonDecoder, type Response }`，下游仅导入 `"unmbt/webstd"` 即可通过 `@webstd.*` 访问完整 Web 标准原语。

### 3.2 `unmbt/ciallo/router` 接口契约

```moonbit
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror RouteConflict {
  DuplicateRoute(meth~ : @http.Method, path~ : String)
  AmbiguousParam(path~ : String, existing~ : String, incoming~ : String)
  InvalidPattern(pattern~ : String, reason~ : String)
}

#derive(Debug, Eq)
pub(all) struct RouteParams {
  values : Array[(String, String)]
}

pub fn RouteParams::RouteParams(values? : Array[(String, String)]) -> RouteParams { ... }
declare pub fn RouteParams::get(self : RouteParams, name : StringView) -> String?
declare pub fn RouteParams::entries(self : RouteParams) -> Array[(String, String)]

#derive(Debug, Eq)
pub(all) struct RouteMatch[T] {
  value : T
  params : RouteParams
  pattern : String
}

/// Radix/Trie 路由表（不透明类型，分段匹配完成后再对单段参数做 RFC 3986 解码以防 %2F 穿越）
declare pub type Router[T]

pub fn[T] Router::Router() -> Router[T] { ... }
declare pub fn[T] Router::add(
  self : Router[T],
  meth : @http.Method,
  pattern : StringView,
  value : T,
) -> Unit raise RouteConflict
declare pub fn[T] Router::match_route(
  self : Router[T],
  meth : @http.Method,
  path : StringView,
) -> RouteMatch[T]? raise @url.UrlError
declare pub fn[T] Router::allowed_methods(self : Router[T], path : StringView) -> Array[@http.Method]
declare pub fn[T] Router::routes(self : Router[T]) -> Array[(@http.Method, String)]
```

### 3.3 `unmbt/ciallo/schema` 接口契约

```moonbit
/// 204 No Content 强类型零开销哨兵（schema_id = "ciallo.NoContent"，OpenAPI 生成无 content 的 204，Eden 映射为 void/Unit）
#derive(Debug, Eq)
pub(all) struct NoContent {}

declare pub impl ToJson for NoContent    // Phase 2 实现时同步附带 pub extend NoContent with ToJson::{to_json}
declare pub impl FromJson for NoContent

/// 一等公民标准 JSON 可空包装器（编码为标准 null | T，打通顶层/容器可空值与 PATCH `field : Nullable[T]?` 三态语义；严禁误用标准库单元素数组 `[v]` 编码的通用 T?）
#derive(Debug, Eq, Hash)
pub(all) enum Nullable[T] {
  Null
  Value(T)
}

declare pub impl[T : ToJson] ToJson for Nullable[T]
declare pub impl[T : FromJson] FromJson for Nullable[T]

/// 基于标准库 moonbitlang/core/encoding/base64 的一等公民 Base64 二进制载荷包装器（替代标准库 \xHH 转义的裸 Bytes，OpenAPI 映射为 format: "byte"）
#derive(Debug, Eq)
pub(all) struct Base64Bytes(Bytes)

declare pub impl ToJson for Base64Bytes
declare pub impl FromJson for Base64Bytes

/// 惰性自引用断环包装器（自定义按 id 判等的 Eq/Debug，既支持 SchemaNode #derive(Debug, Eq)，又杜绝递归类型爆栈并自动聚拢至 #/components/schemas/）
pub struct SchemaRef {
  id : String
  priv build : () -> SchemaNode
}

pub fn SchemaRef::SchemaRef(id~ : String, build~ : () -> SchemaNode) -> SchemaRef { ... }
declare pub fn SchemaRef::resolve(self : SchemaRef) -> SchemaNode
declare pub impl Eq for SchemaRef
declare pub impl Debug for SchemaRef

/// 通用 Schema 元数据（支撑 OpenAPI 3.1 文档、TypeScript JSDoc 注释与 MCP Tool 描述）
#derive(Debug, Eq)
pub(all) struct SchemaMeta {
  description : String?
  format : String?
  pattern : String?
  default : Json?
  deprecated : Bool
}

pub fn SchemaMeta::SchemaMeta(
  description? : String,
  format? : String,
  pattern? : String,
  default? : Json,
  deprecated? : Bool,
) -> SchemaMeta { ... }

#derive(Debug, Eq)
pub(all) struct ObjectField {
  name : String
  schema : SchemaNode
  required : Bool
  description : String?
}

#non_exhaustive
#derive(Debug, Eq)
pub(all) enum SchemaNode {
  Any
  /// 对应 NoContent 哨兵（204 无响应体）
  Empty
  Null
  Boolean(meta~ : SchemaMeta)
  Integer(min~ : Int64?, max~ : Int64?, meta~ : SchemaMeta)
  /// MoonBit 标准库 Int64 / UInt64 的 ToJson 实际输出 JSON String（防 IEEE-754 > 2^53-1 精度丢失）：
  /// OpenAPI 输出 { type: "string", format: "int64", pattern: "^-?[0-9]+$" }，ciallo-eden TS SDK 映射为 string
  Int64String(min~ : Int64?, max~ : Int64?, meta~ : SchemaMeta)
  Number(min~ : Double?, max~ : Double?, meta~ : SchemaMeta)
  String(min_len~ : Int32?, max_len~ : Int32?, meta~ : SchemaMeta)
  Array(items~ : SchemaNode, min_items~ : Int32?, max_items~ : Int32?, meta~ : SchemaMeta)
  /// 对应 Map[String, V] 动态键字典（OpenAPI additionalProperties: value）
  Record(value~ : SchemaNode, meta~ : SchemaMeta)
  /// schema_id 为编译期唯一类型指纹（如 "pkg.UserOut"）
  Object(fields~ : Array[ObjectField], additional_properties~ : Bool, schema_id~ : String?, meta~ : SchemaMeta)
  Enum(values~ : Array[String], meta~ : SchemaMeta)
  Union(variants~ : Array[SchemaNode], meta~ : SchemaMeta)
  Nullable(SchemaNode)
  Ref(SchemaRef)
}

pub fn ObjectField::ObjectField(
  name : String,
  schema : SchemaNode,
  required? : Bool,
  description? : String,
) -> ObjectField { ... }
declare pub fn SchemaNode::empty() -> SchemaNode
declare pub fn SchemaNode::string(min_len? : Int32, max_len? : Int32, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::integer(min? : Int64, max? : Int64, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::int64_string(min? : Int64, max? : Int64, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::number(min? : Double, max? : Double, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::boolean(meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::array(items : SchemaNode, min_items? : Int32, max_items? : Int32, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::record(value : SchemaNode, meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::object(
  fields : Array[ObjectField],
  additional_properties? : Bool,
  schema_id? : String,
  meta? : SchemaMeta,
) -> SchemaNode
declare pub fn SchemaNode::str_enum(values : Array[String], meta? : SchemaMeta) -> SchemaNode
declare pub fn SchemaNode::nullable(inner : SchemaNode) -> SchemaNode
declare pub fn SchemaNode::schema_ref(id~ : String, build~ : () -> SchemaNode) -> SchemaNode
declare pub fn SchemaNode::schema_id(self : SchemaNode) -> String?

#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ValidationIssue {
  /// RFC 6901 JSON Pointer（如 "/user/tags/1"）
  path : String
  message : String
  expected : String
}

pub extend ValidationIssue with ToJson::{to_json}

pub(all) suberror ValidationError {
  InvalidInput(issues~ : Array[ValidationIssue])
}

/// 以内置 Self? 作为零分配类型锚点，规避无关联类型限制与多 Trait 约束分派警告（Warning 0083 / Error 4018）
pub(open) trait Schema {
  fn schema_node(_proxy : Self?) -> SchemaNode
  /// 供字段类型引用（#ciallo.schema 命名结构体覆写返回 SchemaNode::Ref 惰性断环）
  fn schema_ref(_proxy : Self?) -> SchemaNode = _
  /// 确定性代数拼接指纹（如 "ciallo.Page<pkg.UserOut>"）
  fn schema_id(_proxy : Self?) -> String? = _
  /// O(1) 纯布尔动态/敏感传染位：Json 为 true 并沿 Array/Option/Map/Page 向上传染，强制转入轨道 2 白名单裁剪
  fn contains_dynamic_or_sensitive(_proxy : Self?) -> Bool = _
}

impl Schema with fn schema_ref(_proxy : Self?) -> SchemaNode {
  Schema::schema_node(_proxy)
}

impl Schema with fn schema_id(_proxy : Self?) -> String? {
  Schema::schema_node(_proxy).schema_id()
}

impl Schema with fn contains_dynamic_or_sensitive(_proxy : Self?) -> Bool {
  false
}

/// 供业务与 ciallo-gen 生成代码以 @schema.schema_ref_of((None : FieldType?)) 零反射委托给 moonc 消解类型
declare pub fn[T : Schema] schema_of(_proxy : T?) -> SchemaNode
declare pub fn[T : Schema] schema_ref_of(_proxy : T?) -> SchemaNode

/// 全量内置基础类型与泛型容器 Schema 实现（注意：严禁为通用 T? 与裸 Bytes 实现 Schema，详见 ADR-012！）
declare pub impl Schema for Bool
declare pub impl Schema for Int32
declare pub impl Schema for Int64           // 映射为 Int64String（对齐标准库 Int64::to_json 字符串编码）
declare pub impl Schema for UInt32
declare pub impl Schema for UInt64          // 映射为 Int64String（pattern: "^[0-9]+$"）
declare pub impl Schema for Double
declare pub impl Schema for Float
declare pub impl Schema for String
declare pub impl Schema for Base64Bytes     // 映射为 String(format="byte")，基于 core/encoding/base64
declare pub impl Schema for Json            // Any + contains_dynamic_or_sensitive = true
declare pub impl Schema for NoContent       // Empty + schema_id = Some("ciallo.NoContent")
declare pub impl[T : Schema] Schema for Nullable[T]
declare pub impl[T : Schema] Schema for Array[T]
declare pub impl[T : Schema] Schema for FixedArray[T]
declare pub impl[T : Schema] Schema for ReadOnlyArray[T]  // 仅限响应 DTO 使用（标准库无 FromJson for ReadOnlyArray）
declare pub impl[V : Schema] Schema for Map[String, V]

declare pub fn validate_json(value : Json, schema : SchemaNode) -> Array[ValidationIssue]
declare pub fn coerce_string_map(raw : Map[String, String], schema : SchemaNode) -> Json raise ValidationError
declare pub fn coerce_query_params(raw : Map[String, Array[String]], schema : SchemaNode) -> Json raise ValidationError

/// 响应脱敏（Exact Mirror Normalization）：按 SchemaNode 树递归剔除未在 Object Schema 声明的多余字段（如 passwordHash）
declare pub fn normalize_json(value : Json, schema : SchemaNode) -> Json

/// 统一分页契约（定居于 v0.1 四目标纯核，total : Int64 自动按 Int64String 导出至 OpenAPI 3.1 / ciallo-eden）
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct Page[T] {
  items : Array[T]
  total : Int64
  page : Int32
  page_size : Int32
}

declare pub impl[T : Schema] Schema for Page[T]

#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CursorPage[T] {
  items : Array[T]
  next_cursor : String?
  has_more : Bool
}

declare pub impl[T : Schema] Schema for CursorPage[T]
```

### 3.4 `unmbt/ciallo/openapi` 接口契约

```moonbit
#derive(Debug, Eq)
pub(all) struct OpenApiInfo {
  title : String
  version : String
  description : String?
}

pub fn OpenApiInfo::OpenApiInfo(
  title~ : String,
  version~ : String,
  description? : String,
) -> OpenApiInfo { ... }

/// 代数响应载荷分类（同时驱动 OpenAPI 3.1、x-ciallo-eden MoonBit/TS 流式 SDK 与 v0.3 ciallo-mcp）
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum ResponseKind {
  Json(@schema.SchemaNode)
  Empty
  Sse(data_schema~ : @schema.SchemaNode, event_schemas~ : Map[String, @schema.SchemaNode]?)
  Ndjson(item_schema~ : @schema.SchemaNode)
  Raw(content_type~ : String)
}

#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror OpenApiError {
  DuplicateOperationId(operation_id~ : String, first_route~ : String, second_route~ : String)
}

#derive(Debug, Eq)
pub(all) struct ResponseSpec {
  status : Int32
  description : String
  kind : ResponseKind
}

pub fn ResponseSpec::ResponseSpec(
  status~ : Int32,
  description~ : String,
  kind? : ResponseKind,
) -> ResponseSpec { ... }

#derive(Debug, Eq)
pub(all) struct OperationSpec {
  /// 未显式指定时按 method + path 确定性生成（如 "post_users_by_id"）；build_document 检测重复 operation_id 快速报错
  operation_id : String?
  meth : @http.Method
  path : String
  summary : String?
  description : String?
  tags : Array[String]
  deprecated : Bool
  params_schema : @schema.SchemaNode?
  query_schema : @schema.SchemaNode?
  body_schema : @schema.SchemaNode?
  request_body : RequestBodySpec?
  responses : Array[ResponseSpec]
  /// OpenAPI security requirements（`security` 为唯一认证声明来源；`bearer_auth` 已于 Round 6 移除）
  security : Array[SecurityRequirement]
}

pub fn OperationSpec::OperationSpec(
  meth~ : @http.Method,
  path~ : String,
  operation_id? : String,
  summary? : String,
  description? : String,
  tags~ : Array[String] = [],
  deprecated~ : Bool = false,
  params_schema? : @schema.SchemaNode,
  query_schema? : @schema.SchemaNode,
  body_schema? : @schema.SchemaNode,
  request_body? : RequestBodySpec,
  responses~ : Array[ResponseSpec] = [],
  security~ : Array[SecurityRequirement] = [],
) -> OperationSpec { ... }

/// HTTP Bearer 安全需求便捷构造器（默认 scheme 名 `"bearerAuth"`）
declare pub fn bearer_security(
  scheme_name~ : String = "bearerAuth",
  bearer_format? : String,
) -> SecurityRequirement

#derive(Debug, Eq)
pub struct OpenApiDocument {
  info : OpenApiInfo
  operations : Array[OperationSpec]
}

declare pub fn build_document(
  info : OpenApiInfo,
  operations : Array[OperationSpec],
) -> OpenApiDocument raise OpenApiError
/// 自动遍历展开 SchemaRef 聚拢至 #/components/schemas/，并附带 x-ciallo-eden 精确类型与流式扩展元数据
declare pub fn OpenApiDocument::to_json(self : OpenApiDocument) -> Json
declare pub fn schema_to_json(node : @schema.SchemaNode) -> Json
/// 生成内置 Scalar 交互式 API 文档 HTML（支持内网离线替换 script_url 与 custom_css，注入属性严格 HTML 转义防 XSS）
declare pub fn scalar_html(
  title~ : String,
  spec_url? : String,
  script_url? : String,
  custom_css? : String,
) -> String
```

### 3.5 `unmbt/ciallo/runtime` 接口契约

```moonbit
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror RuntimeError {
  Unavailable(String)
  IoFailure(String)
  Timeout(String)
}

/// 零反射、零 unsafe 强类型上下文键（支持在定义 Key 时绑定 ctx.require 缺失状态码，如鉴权 401、租户头 400）
declare pub type ContextKey[T]
pub fn[T] ContextKey::ContextKey(
  name : String,
  missing_status? : Int32,
  missing_detail? : String,
) -> ContextKey[T] { ... }
declare pub fn[T] ContextKey::name(self : ContextKey[T]) -> String
declare pub fn[T] ContextKey::missing_status(self : ContextKey[T]) -> Int32

/// 组装期环境变量与宿主绑定构建器（构建完成后生成运行期纯只读 Env，根除 Native 多协程跨请求状态污染）
declare pub type EnvBuilder

pub fn EnvBuilder::EnvBuilder(vars? : Map[String, String]) -> EnvBuilder { ... }
declare pub fn EnvBuilder::set_var(self : EnvBuilder, key : StringView, value : StringView) -> EnvBuilder
declare pub fn[T] EnvBuilder::bind(self : EnvBuilder, key : ContextKey[T], value : T) -> EnvBuilder
declare pub fn EnvBuilder::build(self : EnvBuilder) -> Env

/// 运行期纯只读环境变量与宿主绑定容器（Native 启动构建一次零拷贝共享，JS Workers 按请求零开销包装宿主 env）
declare pub type Env

pub fn Env::Env(vars? : Map[String, String]) -> Env { ... }
declare pub fn Env::get_var(self : Env, key : StringView) -> String?
declare pub fn Env::require_var(self : Env, key : StringView) -> String raise RuntimeError
declare pub fn[T] Env::get_binding(self : Env, key : ContextKey[T]) -> T?

/// 请求级异步任务托管上下文（Native 走任务组收尾，JS Workers 透传 ctx.waitUntil）
declare pub type ExecutionContext

pub fn ExecutionContext::ExecutionContext(
  schedule_fn? : (async () -> Unit) -> Unit,
) -> ExecutionContext { ... }
declare pub fn ExecutionContext::wait_until(self : ExecutionContext, task : async () -> Unit) -> Unit
declare pub async fn ExecutionContext::drain_background(self : ExecutionContext) -> Unit

/// 可移植键值存储抽象
pub(open) trait KvStore {
  async fn get(Self, key : StringView) -> String? raise RuntimeError
  async fn put(Self, key : StringView, value : StringView, ttl_sec? : Int32) -> Unit raise RuntimeError
  async fn delete(Self, key : StringView) -> Unit raise RuntimeError
}

/// 可移植出站 HTTP 客户端抽象
pub(open) trait HttpClient {
  async fn send(Self, req : @http.Request) -> @http.Response raise RuntimeError
}

/// 可移植单调/墙钟微秒与毫秒时钟抽象（真实时间戳保留 Int64）
pub(open) trait Clock {
  fn now_micros(Self) -> Int64
  fn now_ms(Self) -> Int64 = _
}

impl Clock with fn now_ms(self : Self) -> Int64 {
  self.now_micros() / 1000L
}

/// 统一拓扑启停生命周期契约（Native 收到 SIGTERM 按依赖逆序优雅释放；Workers 模式可被 Tree-shake）
pub(open) trait Lifecycle {
  fn lifecycle_name(Self) -> String
  async fn on_start(Self) -> Unit raise
  async fn on_stop(Self) -> Unit
  async fn run_background(Self) -> Unit = _
}

/// 标准就绪探针契约（供 CapabilityBundle 注册与 ciallo-actuator /readyz 并行聚合）
#derive(Debug, Eq, ToJson)
pub(all) struct HealthStatus {
  name : String
  ok : Bool
  detail : String?
  elapsed_micros : Int64
}

pub extend HealthStatus with ToJson::{to_json}

pub(open) trait HealthCheck {
  fn check_name(Self) -> String
  async fn check(Self) -> HealthStatus
}

/// W3C Trace Context (traceparent / tracestate) 全链路贯通上下文
#derive(Debug, Eq)
pub(all) struct TraceContext {
  trace_id : String
  span_id : String
  parent_span_id : String?
  sampled : Bool
  tracestate : String?
}

declare pub fn parse_traceparent(header : StringView) -> TraceContext?
declare pub fn TraceContext::to_traceparent(self : TraceContext) -> String
declare pub fn TraceContext::new_root(clock : &Clock) -> TraceContext
declare pub fn TraceContext::child_span(self : TraceContext, clock : &Clock) -> TraceContext

pub struct MemoryKv {
  priv data : Map[String, String]
}
pub fn MemoryKv::MemoryKv() -> MemoryKv { ... }
declare pub impl KvStore for MemoryKv

pub struct MockHttpClient {
  priv handler : async (@http.Request) -> @http.Response raise RuntimeError
}
pub fn MockHttpClient::MockHttpClient(
  handler : async (@http.Request) -> @http.Response raise RuntimeError,
) -> MockHttpClient { ... }
declare pub impl HttpClient for MockHttpClient

pub struct FixedClock {
  priv mut current_micros : Int64
  priv step_micros : Int64
}
pub fn FixedClock::FixedClock(start_micros? : Int64, step_micros? : Int64) -> FixedClock { ... }
declare pub fn FixedClock::advance(self : FixedClock, delta_micros : Int64) -> Unit
declare pub impl Clock for FixedClock
```

### 3.6 `unmbt/ciallo/core` 接口契约

```moonbit
/// 统一应用组装期受检异常（覆盖路由冲突、重复依赖注册、重复 operation_id 与运行期冻结后篡改）
#non_exhaustive
#derive(Debug)
pub(all) suberror AppBuildError {
  DuplicateRoute(meth~ : @http.Method, path~ : String, loc~ : SourceLoc?)
  AmbiguousParam(path~ : String, existing~ : String, incoming~ : String, loc~ : SourceLoc?)
  InvalidPattern(pattern~ : String, reason~ : String, loc~ : SourceLoc?)
  DuplicateProvider(key_name~ : String, loc~ : SourceLoc?)
  DuplicateOperationId(operation_id~ : String, routes~ : (String, String))
  AlreadyFrozen(loc~ : SourceLoc?)
}

declare pub impl Eq for AppBuildError

#non_exhaustive
pub(all) suberror HttpError {
  BadRequest(String, loc~ : SourceLoc?)                                        // 400（仅报文语法破损：非法 URL %XX / 畸形 JSON 语法 / 非法头）
  Unauthorized(String, loc~ : SourceLoc?)                                      // 401
  Forbidden(String, loc~ : SourceLoc?)                                         // 403
  NotFound(String, loc~ : SourceLoc?)                                          // 404
  MethodNotAllowed(Array[@http.Method], loc~ : SourceLoc?)                     // 405（自动附带 Allow 头）
  PayloadTooLarge(Int64, loc~ : SourceLoc?)                                    // 413（超出 max_body_bytes 上限）
  UnsupportedMediaType(String, loc~ : SourceLoc?)                              // 415（缺失或错误的 Content-Type）
  UnprocessableEntity(Array[@schema.ValidationIssue], loc~ : SourceLoc?)       // 422（语法合法但通不过 path/query/header/body 类型或 Schema 约束）
  TooManyRequests(String, loc~ : SourceLoc?)                                   // 429
  InternalError(String, loc~ : SourceLoc?)                                     // 500
  Custom(status~ : Int32, code~ : String, message~ : String, extensions~ : Map[String, Json]?, loc~ : SourceLoc?)
}

/// RFC 9457 (Problem Details) 标准化错误输出（application/problem+json）
/// 严禁 #derive(ToJson)：必须手写 ToJson / FromJson 将 type_uri 输出为 "type"、省略 None 字段，
/// 并将 extensions 平铺合并至顶层 JSON 对象（同时保护 "type"|"title"|"status"|"detail"|"instance" 不被覆盖）
#derive(Debug, Eq)
pub(all) struct ProblemDetails {
  type_uri : String
  title : String
  status : Int32
  detail : String
  instance : String?
  code : String
  trace_id : String?
  errors : Array[@schema.ValidationIssue]?
  source_loc : String?       // 服务端日志/Trace 永保 loc；仅 AppOptions(debug=true) 下向客户端填充输出，生产模式强制置 None 防路径泄露
  extensions : Map[String, Json]
}

declare pub impl ToJson for ProblemDetails    // Phase 3 实现时同步附带 pub extend ProblemDetails with ToJson::{to_json}
declare pub impl FromJson for ProblemDetails

/// 注意：#callsite(autofill(loc)) 在 moonc v1.0.0-rc1 不支持挂在无函数体的 declare 上，故与构造器一样使用 { ... } 占位
#callsite(autofill(loc))
pub fn HttpError::bad_request(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::unauthorized(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::forbidden(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::not_found(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::method_not_allowed(allowed : Array[@http.Method], loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::payload_too_large(max_bytes : Int64, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::unsupported_media_type(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::unprocessable(issues : Array[@schema.ValidationIssue], loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::too_many_requests(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::internal(detail : String, loc~ : SourceLoc) -> HttpError { ... }
#callsite(autofill(loc))
pub fn HttpError::custom(
  status~ : Int32,
  code~ : String,
  message~ : String,
  extensions? : Map[String, Json],
  loc~ : SourceLoc,
) -> HttpError { ... }
declare pub fn HttpError::to_problem(
  self : HttpError,
  trace_id? : String,
  instance? : String,
  debug? : Bool,
) -> ProblemDetails
declare pub fn HttpError::to_response(
  self : HttpError,
  trace_id? : String,
  instance? : String,
  debug? : Bool,
) -> @http.Response

/// 内置客户端对端地址键（利用顶层 declare pub let 保证全局唯一 ID，由 ciallo-native / Edge 适配器按需写入，保持 webstd/http.Request 100% 纯净）
declare pub let remote_addr_key : @runtime.ContextKey[String]

#derive(Debug, Eq, Hash)
pub(all) enum Scope {
  Local
  Scoped
  Global
}

#derive(Debug, Eq, Hash)
pub(all) struct PluginMeta {
  name : String
  seed : String?
}

pub fn PluginMeta::PluginMeta(name~ : String, seed? : String) -> PluginMeta { ... }

#derive(Debug, Eq, Hash)
pub(all) enum LifecyclePhase {
  Request
  Parse
  Transform
  BeforeHandle
  Handle
  AfterHandle
  MapResponse
  AfterResponse
  OnError
}

#derive(Debug, Eq)
pub(all) struct TraceEvent {
  phase : LifecyclePhase
  start_micros : Int64
  end_micros : Int64
  duration_micros : Int64
}

#derive(Debug, Eq)
pub(all) struct TraceSummary {
  meth : @http.Method
  path : String
  pattern : String?
  status : Int32
  total_micros : Int64
  events : Array[TraceEvent]
}

/// 路径参数强类型提取契约（无关联类型，配合 ctx.param_as("id") 原生 raise 传播并统一收口为 422 UnprocessableEntity）
pub(open) trait FromParam {
  fn from_param(name : String, raw : StringView) -> Self raise @schema.ValidationError
}

declare pub impl FromParam for String
declare pub impl FromParam for Int32
declare pub impl FromParam for Int64
declare pub impl FromParam for UInt32
declare pub impl FromParam for UInt64
declare pub impl FromParam for Bool

/// 统一返回值转换契约（无关联类型）
pub(open) trait IntoResponse {
  fn into_response(Self) -> @http.Response
}

declare pub impl IntoResponse for @http.Response
declare pub impl IntoResponse for String
declare pub impl IntoResponse for Bytes
declare pub impl IntoResponse for Json
declare pub impl IntoResponse for @schema.NoContent

/// 请求级上下文（内部采用 Unread | Buffered(Bytes, Json?) | StreamConsumed 三态缓存与头/Cookie 操作队列）
declare pub type Context

declare pub fn Context::request(self : Context) -> @http.Request
declare pub fn Context::params(self : Context) -> @router.RouteParams
declare pub fn Context::trace_ctx(self : Context) -> @runtime.TraceContext
declare pub fn Context::param(self : Context, name : StringView) -> String?
declare pub fn Context::query(self : Context, key : StringView) -> String? raise HttpError
declare pub fn Context::queries(self : Context) -> Map[String, Array[String]] raise HttpError
declare pub fn Context::cookie(self : Context, name : StringView) -> String?
declare pub fn Context::cookies(self : Context) -> Map[String, String]
declare pub fn Context::header(self : Context, name : StringView) -> String?
declare pub fn Context::trace_id(self : Context) -> String
/// 请求体级联读取（默认受 AppOptions.default_max_body_bytes = 4 MiB 保护，超限立即抛 413 PayloadTooLarge）
declare pub async fn Context::bytes(self : Context, max_bytes? : Int64) -> Bytes raise
declare pub async fn Context::text(self : Context, max_bytes? : Int64) -> String raise
declare pub async fn Context::json(self : Context, max_bytes? : Int64) -> Json raise
declare pub fn[T : FromJson] Context::decode_json(self : Context, raw : Json) -> T raise HttpError
/// MoonBit 原生 raise 强类型 Extractor（对外统一 raise HttpError：语法破损 400 / Content-Type 错 415 / 超限 413 / path|query|body 类型或 Schema 违例统一 422；query_as 自动复用 Stage 3 已缓存 Coerced Json 零二次校验）
declare pub fn[T : FromParam] Context::param_as(self : Context, name : StringView) -> T raise HttpError
declare pub fn[T : FromJson + @schema.Schema] Context::query_as(self : Context) -> T raise HttpError
declare pub async fn[T : FromJson + @schema.Schema] Context::json_as(self : Context, max_bytes? : Int64) -> T raise HttpError
declare pub async fn[T : FromJson + @schema.Schema] Context::json_as_opt(self : Context, max_bytes? : Int64) -> T? raise HttpError

/// 请求级上下文读取（Round 6 起 get/require/state/get_state 统一查找链：请求 locals -> app.provide() providers -> Env 绑定）
declare pub fn[T] Context::set(self : Context, key : @runtime.ContextKey[T], value : T) -> Unit
declare pub fn[T] Context::get(self : Context, key : @runtime.ContextKey[T]) -> T?
/// 仅读取请求级 locals（不回退 providers 或 Env），用于保留更早 hook 显式设置的请求局部覆盖
declare pub fn[T] Context::get_local(self : Context, key : @runtime.ContextKey[T]) -> T?
/// require 缺失时按 ContextKey::missing_status / missing_detail 抛对应 HttpError（默认 401）
declare pub fn[T] Context::require(self : Context, key : @runtime.ContextKey[T]) -> T raise HttpError

/// 应用级依赖容器语义别名：同样走 locals -> providers -> env 统一查找链；state 缺失固定抛 500 InternalError，get_state 返回 T?
declare pub fn[T] Context::state(self : Context, key : @runtime.ContextKey[T]) -> T raise HttpError
declare pub fn[T] Context::get_state(self : Context, key : @runtime.ContextKey[T]) -> T?

/// 响应元数据操作（按明确优先级矩阵在 7. MapResponse 合成，完美支撑 *_typed 路由写状态码、头与 Set-Cookie）
declare pub fn Context::status(self : Context, code : Int32) -> Unit
declare pub fn Context::set_header(self : Context, name : StringView, value : StringView) -> Unit
declare pub fn Context::append_header(self : Context, name : StringView, value : StringView) -> Unit
declare pub fn Context::remove_header(self : Context, name : StringView) -> Unit
declare pub fn Context::set_cookie(self : Context, cookie : @http.Cookie) -> Unit
declare pub fn Context::delete_cookie(
  self : Context,
  name : StringView,
  path? : String,
  domain? : String,
) -> Unit

declare pub fn Context::env(self : Context) -> @runtime.Env
declare pub fn Context::exec_ctx(self : Context) -> @runtime.ExecutionContext
/// 轨道 1（编译期脱敏快路径）：当 !T::contains_dynamic_or_sensitive() 且 schema_id 匹配（或未声明 response_schema）时置 normalized=true
declare pub fn[T : ToJson + @schema.Schema] Context::ok(self : Context, dto : T) -> @http.Response
declare pub fn[T : ToJson + @schema.Schema] Context::created(self : Context, dto : T) -> @http.Response
declare pub fn Context::no_content(self : Context) -> @http.Response
/// 轨道 2（动态 JSON 兜底轨道）：配合 RouteOptions::response_schema 在 MapResponse 按 SchemaNode 树自动白名单裁剪
declare pub fn Context::json_response(self : Context, value : Json, status? : Int32) -> @http.Response
declare pub fn Context::text_response(self : Context, text : StringView, status? : Int32) -> @http.Response
/// SSE 响应（在 core 层内建基于有界 @async.Queue + with_timeout_opt(queue.get) 的取消安全 `: ping\n\n` 心跳，Native 与 JS 共享）
declare pub fn Context::sse_events(self : Context, next_event : async () -> @http.SseEvent? raise) -> @http.Response
declare pub fn Context::ndjson(self : Context, next_item : async () -> Json? raise) -> @http.Response

pub(all) struct RouteOptions {
  operation_id : String?
  status : Int32?
  summary : String?
  description : String?
  tags : Array[String]
  deprecated : Bool
  max_body_bytes : Int64?
  sse_heartbeat_ms : Int32?
  params_schema : @schema.SchemaNode?
  query_schema : @schema.SchemaNode?
  body_schema : @schema.SchemaNode?
  request_body : @openapi.RequestBodySpec?
  response_schema : @schema.SchemaNode?
  response_kind : @openapi.ResponseKind?
  error_responses : Array[@openapi.ResponseSpec]
  /// OpenAPI security requirements；`security` 为路由认证声明唯一来源（`bearer_auth` 已于 Round 6 移除）
  security : Array[@openapi.SecurityRequirement]
  hide_from_openapi : Bool
  allow_sparse_fields : Bool
  before_handle : Array[async (Context) -> @http.Response?]
  around : Array[AroundHook]
  after_handle : Array[async (Context, @http.Response) -> @http.Response]
}

pub fn RouteOptions::RouteOptions(
  operation_id? : String,
  status? : Int32,
  summary? : String,
  description? : String,
  tags~ : Array[String] = [],
  deprecated~ : Bool = false,
  max_body_bytes? : Int64,
  sse_heartbeat_ms? : Int32,
  params_schema? : @schema.SchemaNode,
  query_schema? : @schema.SchemaNode,
  body_schema? : @schema.SchemaNode,
  request_body? : @openapi.RequestBodySpec,
  response_schema? : @schema.SchemaNode,
  response_kind? : @openapi.ResponseKind,
  error_responses~ : Array[@openapi.ResponseSpec] = [],
  security~ : Array[@openapi.SecurityRequirement] = [],
  hide_from_openapi~ : Bool = false,
  allow_sparse_fields~ : Bool = false,
  before_handle~ : Array[async (Context) -> @http.Response?] = [],
  around~ : Array[AroundHook] = [],
  after_handle~ : Array[async (Context, @http.Response) -> @http.Response] = [],
) -> RouteOptions { ... }

/// 类型锚点链式契约糖（规避 MoonBit 无 `.query[Q]()` turbofish 语法导致的 E4027/E4091：调用写 `.with_query((None : ListQuery?))`）
declare pub fn[P : @schema.Schema] RouteOptions::with_params(self : RouteOptions, _proxy : P?) -> RouteOptions
declare pub fn[Q : @schema.Schema] RouteOptions::with_query(self : RouteOptions, _proxy : Q?) -> RouteOptions

#derive(Debug, Eq)
pub(all) struct AppOptions {
  prefix : String?
  /// 开发态调试开关（默认 false）：仅在 debug=true 时在 ProblemDetails 输出 source_loc 与内部异常详情
  debug : Bool
  /// 全局默认请求体字节上限（默认 4 * 1024 * 1024 = 4 MiB）
  default_max_body_bytes : Int64
  /// 可选开启尾斜杠规范化 308 Permanent Redirect（默认 false 无感兼容；严禁用 301/302 以免将 POST 改写为 GET）
  strict_trailing_slash_redirect : Bool
  /// SSE 默认保活心跳间隔毫秒（默认 Some(15_000) 发送 ": ping\n\n" 兼做断连探活，None 禁用）
  default_sse_heartbeat_ms : Int32?
}

pub fn AppOptions::AppOptions(
  prefix? : String,
  debug? : Bool,
  default_max_body_bytes? : Int64,
  strict_trailing_slash_redirect? : Bool,
  default_sse_heartbeat_ms? : Int32?,
) -> AppOptions { ... }

pub type Handler = async (Context) -> @http.Response raise
pub type EarlyHook = async (Context) -> @http.Response? raise
pub type ContextHook = async (Context) -> Unit raise
pub type ResponseHook = async (Context, @http.Response) -> @http.Response raise
pub type ErrorMapper = async (Context, Error) -> @http.Response?
pub type TraceListener = (TraceSummary) -> Unit

/// ciallo 应用引擎（组装期可变 Builder，首次调用 App::fetch 或显式 App::freeze 后拍平冻结为只读结构，此后篡改抛 AppBuildError::AlreadyFrozen）
declare pub type App

pub fn App::App(
  prefix? : String,
  options? : AppOptions,
  clock? : &@runtime.Clock,
) -> App { ... }

declare pub fn App::freeze(self : App) -> App raise AppBuildError

/// 阶段 1 Request 位于路由匹配之前，严格限定为根应用全局级（无 scope 参数，类型级消除子路由组误用）；
/// 在带非根 prefix 的 guard_group 内注册的 on_request 会自动包装为段边界前缀守卫（仅匹配该前缀请求），
/// 无前缀 guard_group 注册 on_request 抛 AppBuildError::InvalidGuardConfig；use_bundle / use_plugin 的 Stage 1 hook 向上传播到根
declare pub fn App::on_request(self : App, hook : EarlyHook) -> App raise AppBuildError
declare pub fn App::on_parse(self : App, scope? : Scope, hook : ContextHook) -> App raise AppBuildError
declare pub fn App::on_transform(self : App, scope? : Scope, hook : ContextHook) -> App raise AppBuildError
declare pub fn App::on_before_handle(self : App, scope? : Scope, hook : EarlyHook) -> App raise AppBuildError
declare pub fn App::on_around(self : App, scope? : Scope, hook : AroundHook) -> App raise AppBuildError
declare pub fn App::on_after_handle(self : App, scope? : Scope, hook : ResponseHook) -> App raise AppBuildError
declare pub fn App::on_map_response(self : App, scope? : Scope, hook : ResponseHook) -> App raise AppBuildError
declare pub fn App::on_after_response(self : App, scope? : Scope, hook : async (Context, @http.Response) -> Unit) -> App raise AppBuildError
declare pub fn App::on_error(self : App, scope? : Scope, mapper : ErrorMapper) -> App raise AppBuildError
declare pub fn App::on_trace(self : App, scope? : Scope, listener : TraceListener) -> App raise AppBuildError

/// 标准插件组合协议（MoonBit 版 Spring Boot Starter：一键装配能力 + /readyz + Trace + Lifecycle）
pub(open) trait CapabilityBundle {
  fn meta(Self) -> PluginMeta
  fn install(Self, app : App) -> Unit raise AppBuildError
}

/// 深拷贝挂载子应用容器快照（保证同一 plugin 实例可安全复用于多个父应用/单测互不污染）
declare pub fn App::use_plugin(
  self : App,
  meta? : PluginMeta,
  plugin : App,
) -> App raise AppBuildError

declare pub fn App::use_bundle(
  self : App,
  bundle : &CapabilityBundle,
) -> App raise AppBuildError

/// 强类型应用级依赖注入（重复注册同一 ContextKey 默认抛出 AppBuildError::DuplicateProvider，除非显式传 allow_override=true；注意避开保留字 override）
declare pub fn[T] App::provide(
  self : App,
  key : @runtime.ContextKey[T],
  value : T,
  allow_override? : Bool,
) -> App raise AppBuildError
declare pub fn App::register_lifecycle(self : App, component : &@runtime.Lifecycle) -> App raise AppBuildError
declare pub fn App::register_health_check(self : App, probe : &@runtime.HealthCheck) -> App raise AppBuildError
declare pub fn App::health_checks(self : App) -> Array[&@runtime.HealthCheck]
declare pub async fn App::start_lifecycles(self : App, group? : @async.TaskGroup) -> Unit raise
declare pub fn App::spawn_lifecycle_tasks(self : App, group : @async.TaskGroup) -> Unit
declare pub async fn App::stop_lifecycles(self : App) -> Unit

declare pub fn App::guard_group(
  self : App,
  prefix? : String,
  before_handle? : Array[EarlyHook],
  params_schema? : @schema.SchemaNode,
  query_schema? : @schema.SchemaNode,
  security? : Array[@openapi.SecurityRequirement],
  tags? : Array[String],
  configure : (App) -> Unit raise AppBuildError,
) -> App raise AppBuildError

/// 主力强类型契约路由：注册期自动写入 Req/Resp SchemaNode 供 OpenAPI & Eden & MCP 使用；Resp 为 NoContent 时自动输出 204 无体响应
declare pub fn[Resp : ToJson + @schema.Schema] App::get_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options? : RouteOptions,
  handler : async (Context) -> Resp raise,
) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::post_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options? : RouteOptions,
  handler : async (Context, Req) -> Resp raise,
) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::put_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options? : RouteOptions,
  handler : async (Context, Req) -> Resp raise,
) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::patch_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options? : RouteOptions,
  handler : async (Context, Req) -> Resp raise,
) -> App raise AppBuildError
declare pub fn[Resp : ToJson + @schema.Schema] App::delete_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options? : RouteOptions,
  handler : async (Context) -> Resp raise,
) -> App raise AppBuildError

/// 强类型流式契约路由：编译器自动捕获帧类型 Frame 的 SchemaNode 写入 ResponseKind::Sse / Ndjson，零手工元数据漂移
declare pub fn[Frame : ToJson + @schema.Schema] App::get_sse_typed(
  self : App,
  path : StringView,
  options? : RouteOptions,
  handler : async (Context) -> (async () -> @http.TypedSseEvent[Frame]? raise) raise,
) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema, Frame : ToJson + @schema.Schema] App::post_sse_typed(
  self : App,
  path : StringView,
  options? : RouteOptions,
  handler : async (Context, Req) -> (async () -> @http.TypedSseEvent[Frame]? raise) raise,
) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema, Item : ToJson + @schema.Schema] App::post_ndjson_typed(
  self : App,
  path : StringView,
  options? : RouteOptions,
  handler : async (Context, Req) -> (async () -> Item? raise) raise,
) -> App raise AppBuildError

/// 逃生舱动态路由（用于自定义二进制响应或动态 JSON）
declare pub fn App::route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options? : RouteOptions,
  handler : Handler,
) -> App raise AppBuildError
declare pub fn App::get(self : App, path : StringView, options? : RouteOptions, handler : Handler) -> App raise AppBuildError
declare pub fn App::post(self : App, path : StringView, options? : RouteOptions, handler : Handler) -> App raise AppBuildError
declare pub fn App::put(self : App, path : StringView, options? : RouteOptions, handler : Handler) -> App raise AppBuildError
declare pub fn App::patch(self : App, path : StringView, options? : RouteOptions, handler : Handler) -> App raise AppBuildError
declare pub fn App::delete(self : App, path : StringView, options? : RouteOptions, handler : Handler) -> App raise AppBuildError

/// 生成 OpenAPI 3.1 文档（路径未显式声明 params_schema 的 `:param` 自动补 string + required: true；重复 operation_id 抛 AppBuildError::DuplicateOperationId）
declare pub fn App::openapi_document(
  self : App,
  info : @openapi.OpenApiInfo,
) -> @openapi.OpenApiDocument raise AppBuildError

/// 框架唯一中立调度入口（Total Function：所有异常与校验错误内部收口为标准 @http.Response）
declare pub async fn App::fetch(
  self : App,
  req : @http.Request,
  env? : @runtime.Env,
  exec_ctx? : @runtime.ExecutionContext,
) -> @http.Response
```

### 3.7 `unmbt/ciallo-native`、`unmbt/ciallo-js` 与 `unmbt/ciallo` 根包门面契约

```moonbit
// --- unmbt/ciallo-native (packages/adapter-native, supported_targets = "-all+native") ---
#derive(Debug, Eq)
pub(all) struct NativeServerOptions {
  host : String
  port : Int32
  max_connections : Int32
  reuse_addr : Bool
  /// 是否注册进程全局 SIGINT/SIGTERM 信号取消钩子（默认 true；并行单测传 false 并直接通过 server_task.cancel() 触发无干扰优雅排空）
  install_signal_handlers : Bool
  /// 直接使用 Int32（上限约 24.85 天），与 @async.with_timeout(_opt) 零转换对齐
  request_timeout_ms : Int32?
  /// 空闲 Keep-Alive 连接等待下一次请求头的超时毫秒数（默认 65_000ms，略高于主流 LB 60s）
  keep_alive_timeout_ms : Int32
  /// 新建连接首次读取完整 HTTP 请求头的超时毫秒数（默认 15_000ms，防 Slowloris 连接耗尽）
  header_timeout_ms : Int32
  /// 单次请求体分块读取超时毫秒数（默认 15_000ms，防 RUDY 慢速 Body 耗尽连接）
  body_read_timeout_ms : Int32
  /// 请求 URL 最大字节数（默认 8_192，超限返回 414 并断连）
  max_url_bytes : Int32
  /// 请求头总字节上限（默认 65_536，超限返回 431 并断连）
  max_header_bytes : Int32
  /// 单条 WebSocket 消息最大字节数（默认 16 MiB）
  max_ws_message_bytes : Int64
  shutdown_timeout_ms : Int32
  /// URL 补全优先级：public_origin > (proxy.enabled=true 时按 proxy.strategy 解析代理头) > 校验后的 Host 头 > http://{listen_addr}
  public_origin : String?
  /// 反向代理信任配置（与 `ciallo-js` 共享 `TrustProxyOptions`）
  proxy : TrustProxyOptions
}

pub fn NativeServerOptions::NativeServerOptions(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
  max_connections~ : Int32 = 1024,
  reuse_addr~ : Bool = true,
  install_signal_handlers~ : Bool = true,
  request_timeout_ms? : Int32,
  keep_alive_timeout_ms~ : Int32 = 65_000,
  header_timeout_ms~ : Int32 = 15_000,
  body_read_timeout_ms~ : Int32 = 15_000,
  max_url_bytes~ : Int32 = 8_192,
  max_header_bytes~ : Int32 = 65_536,
  max_ws_message_bytes~ : Int64 = 16_777_216L,
  shutdown_timeout_ms~ : Int32 = 5000,
  public_origin? : String,
  proxy~ : TrustProxyOptions = TrustProxyOptions::TrustProxyOptions(),
) -> NativeServerOptions { ... }

declare pub async fn serve(
  app : @core.App,
  options~ : NativeServerOptions = ...,
  env~ : @runtime.Env = ...,
  on_listen? : (Int32) -> Unit,
) -> Unit

// --- unmbt/ciallo-js (packages/adapter-js, supported_targets = "-all+js") ---
/// 注意：moonc v1.0.0-rc1 已废弃在 `extern "js"` 边界传递 `Array[T]`（Warning [0020]），内部互操作须统一采用 `FixedArray[T]` 或 `Bytes`
#external
pub type JsRequest

#external
pub type JsResponse

#external
pub type JsEnv

#external
pub type JsExecutionContext

#external
pub type JsFetcher

declare pub fn JsEnv::has(self : JsEnv, key : String) -> Bool
declare pub fn JsEnv::get_var(self : JsEnv, key : String) -> String?
declare pub fn JsEnv::copy_vars(
  self : JsEnv,
  builder : @runtime.EnvBuilder,
  keys : Array[String],
) -> @runtime.EnvBuilder
declare pub fn JsEnv::get_fetcher(self : JsEnv, key : String) -> JsFetcher?
declare pub fn[T] JsEnv::get_binding_raw(self : JsEnv, key : String) -> T?

// `CfAssetsSource` 位于独立 `--target js` 包 `unmbt/ciallo-static-cf`（`packages/kit-static-cf`，`-all+js`），
// 通过 `import { "unmbt/ciallo-static-cf" @cf }` 使用 `@cf.CfAssetsSource`；`adapter-js` 与 `ciallo-static` 互不依赖。

#derive(Debug, Eq)
pub(all) struct JsServeOptions {
  host : String
  port : Int32
  proxy : @core.TrustProxyOptions
  public_origin : String?
  install_signal_handlers : Bool
  shutdown_timeout_ms : Int32
  /// 空闲 Keep-Alive 超时毫秒数（与 `NativeServerOptions.keep_alive_timeout_ms` 对齐，默认 65_000；Round 6 前为 `idle_timeout_seconds`）
  keep_alive_timeout_ms : Int32
  max_ws_message_bytes : Int64
}

pub fn JsServeOptions::JsServeOptions(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
  proxy~ : TrustProxyOptions = TrustProxyOptions::TrustProxyOptions(),
  public_origin? : String,
  install_signal_handlers~ : Bool = false,
  shutdown_timeout_ms~ : Int32 = 5000,
  keep_alive_timeout_ms~ : Int32 = 65_000,
  max_ws_message_bytes~ : Int64 = 16_777_216L,
) -> JsServeOptions { ... }

declare pub fn to_fetch_handler(
  app : @core.App,
  env_mapper? : (JsEnv) -> @runtime.Env,
  proxy? : @core.TrustProxyOptions,
  public_origin? : String,
) -> (JsRequest, JsEnv, JsExecutionContext) -> @js_async.Promise[JsResponse]

declare pub fn to_fetch_handler_with_ws(
  app : @core.App,
  ws_routes~ : Map[String, JsWsHandler],
  env_mapper? : (JsEnv) -> @runtime.Env,
  proxy? : @core.TrustProxyOptions,
  public_origin? : String,
) -> (JsRequest, JsEnv, JsExecutionContext) -> @js_async.Promise[JsResponse]

declare pub async fn serve(
  app : @core.App,
  options~ : JsServeOptions = ...,
  env_mapper? : (JsEnv) -> @runtime.Env,
  on_listen? : (Int32) -> Unit,
) -> JsHttpServer
```

### 3.8 `unmbt/ciallo-gen`（双模 `rule`/`dev_build` 统一代码生成与 OpenAPI 驱动 `ciallo-eden`）

`packages/gen`（`unmbt/ciallo-gen`）统一承接 Web 与数据层的构建期零反射代码生成（见 [ADR-007](../decisions/007-unified-codegen-dual-track-normalization-and-extractors.md)、[ADR-010](../decisions/010-phase0-precheck-resolutions.md) 与 [ADR-011](../decisions/011-v1-rc1-alignment-and-contract-hardening.md)）：

- **分发与零割裂双模自举（MoonBit `v1.0.0-rc1+` 原生方案）**：
  - CLI 入口 `unmbt/ciallo-gen/cmd/ciallo-gen` 编译支持线性内存 `wasm` 目标（使用标准库 `moonbitlang/core/async/fs` 的 `@fs.read_text` / `@fs.write_text` / `@fs.readdir(..., sort=true)` 与 `moonbitlang/core/env` 的 `@env.args()`，已实证在 `moonrun` / `moonx` 下跨平台通畅）；
  - **外部下游 `moon.mod`**：声明 `rule(name: "ciallo_schema", command: "moonx unmbt/ciallo-gen/cmd/ciallo-gen@0.5.0 schema $input -o $output")`；
  - **本仓库内部 `examples/*` `moon.mod`**：声明同名 `rule(name: "ciallo_schema", command: "moonrun ../../_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm schema $input -o $output")`（直接运行工作区已编译 `wasm` 产物，避免嵌套 `moon run` 争抢根 `_build/.moon-lock`）；
  - **业务侧 `moon.pkg`（内外 100% 一致）**：
    ```moonbit
    dev_build(
      rule: "ciallo_schema",
      input: "dto.mbt",
      output: "dto.schema.gen.mbt",
    )
    ```
    生成产物 `*.gen.mbt` 提交入库并由 CI 执行 `--check` 校验无漂移（下游 `moon add` 依赖包时绝不触发 `dev_build`）。
- **核心子命令与 AST 边界策略**：
  - **`ciallo-gen schema`**：支持 `struct`（含泛型与 `#ciallo.serde(rename_all=...)`/`#ciallo.rename(...)`）、Newtype、纯无载荷 `enum` 以及带载荷的 Tagged ADT `enum`（支持 `#ciallo.tag("type")` 自定义判别键，生成 `OneOf` Schema 与对应的 `ToJson`/`FromJson`）。**严格单一规范拼写（ADR-013）**：仅接受 `moon fmt` / `moon fix` 后的规范拼写 `Int32`、`UInt32` 与后缀 `T?`（遇旧写法 `Int`、`UInt` 或 `Option[T]` 直接输出带源码行号的诊断错误提示先格式化）；对结构体直接字段剥离外层 `T?` 生成 `ObjectField(required=false)` + 内部 `@schema.schema_ref_of((None : T?))`（严格对齐 `T | undefined`；配合 `Nullable[T]?` 原生表达 `PATCH` 三态）。
  - **`ciallo-gen eden --from openapi.json`（`v0.1`）**：配合 `@ciallo_testing.sync_openapi` 测试快照闭环，统一消费应用导出的 `openapi.json`（含 `#/components/schemas/`、`operationId`、`ResponseKind` 流式契约与 `x-ciallo-eden` 扩展），同时导出：① **强类型 MoonBit RPC SDK**；② **零依赖 TypeScript SDK（`.ts` + `.d.ts`）**（`NoContent` 映射为 `Promise<void>`，`Int64String` 严格映射为 `string`，`Nullable[T]` 映射为 `T | null`，可选字段 `T?` 映射为 `field?: T`，SSE/NDJSON 生成强类型 `AsyncGenerator<Frame>`，含全分支错误联合类型与 `--check` 漂移门禁）。
  - **`ciallo-gen wire` / `ciallo-gen orm` / `ciallo-gen migrate`（`v0.2`）**：编译期 DI `wire`（按包目录字典序扫描 `#ciallo.provider`，静态校验依赖 DAG）随多层数据组件在 `v0.2` 一并交付；同时解析 `#orm.*`/`#orm.sql` 生成 `*.orm.gen.mbt`（含包内 `UserQueries[E]`），并提供数据库迁移 `diff` / `status` / `apply` / `verify` / `seed`。

### 3.9 `unmbt/ciallo-testing`（研发与测试工具包）

```moonbit
// --- unmbt/ciallo-testing (packages/testing, supported_targets = "-all+native+js+wasm") ---
declare pub type TestClient

pub fn TestClient::TestClient(app : @core.App, env? : @runtime.Env) -> TestClient { ... }
declare pub fn TestClient::with_bearer(self : TestClient, token : StringView) -> TestClient
declare pub fn TestClient::clear_cookies(self : TestClient) -> Unit
declare pub async fn TestClient::request(self : TestClient, req : @http.Request) -> @http.Response
declare pub async fn TestClient::get(self : TestClient, path : StringView, headers? : @http.Headers) -> @http.Response
declare pub async fn TestClient::post_json(self : TestClient, path : StringView, body : Json, headers? : @http.Headers) -> @http.Response
/// 契约快照导出与防陈腐校验辅助器（在 moon test 中落盘 openapi.json 联动 dev_build 生成 ciallo-eden SDK；CI 传 check_only=true 防漂移）
declare pub async fn sync_openapi(
  app : @core.App,
  info : @openapi.OpenApiInfo,
  out_path : StringView,
  check_only? : Bool,
) -> Unit raise
// v0.2 增补 ORM 事务回滚辅助器：with_rollback_tx(db, async fn(tx) { ... })
```

### 3.10 外围生态版图契约（`v0.3` `ciallo-kit` 微包集群与 `ciallo-mcp` / `ciallo-mcp/stdio`）

所有外围能力均独立成包、按需 Tree-shake，严禁反向依赖或污染 `unmbt/webstd` 与 `unmbt/ciallo` 纯核（详见 [ADR-008](../decisions/008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md) ~ [ADR-014](../decisions/014-mcp-stdio-server-and-stderr-logging.md)）：

- **`unmbt/ciallo-config`**：分层配置覆盖（Defaults → TOML/JSON → Dotenv → Env → Workers Binding）+ `SchemaNode` 启动期 Fail-Fast（env/dotenv 标量自动 `trim()`、`Array(String)` CSV 拆分、可选/可空空串归 `None`/`null`）+ **`Secret[T]`**（`priv value : T`，`impl Debug` / `impl Show` / `impl ToJson` 永远返回 `"[REDACTED]"`，仅可显式 `.expose()` 读取）；
- **`unmbt/ciallo-problem`**（含 `bad_request`/`unauthorized`/`forbidden`/`not_found`/`conflict`/`unprocessable_entity`/`too_many_requests`/`internal`/`service_unavailable`/`gateway_timeout` 常用 `#callsite` 构造器） / **`ciallo-log`**（含同步 `StderrSink` 与 `Logger::stderr`，防止 MCP Stdio 下 `stdout` 污染） / **`ciallo-id`**（UUIDv7 主推 + ULID + Snowflake；分页契约 `Page[T]` / `CursorPage[T]` 已前置统一在 `unmbt/ciallo/schema`）；
- **`unmbt/ciallo-security`**（CORS / CSRF / Helmet / JWT & PASETO / Argon2id / RBAC & ABAC Guard）；
- **`unmbt/ciallo-resilience`**（基于 `KvStore` 的 Rate Limiter、Stripe 风格 `Idempotency-Key`、Timeout / Circuit Breaker / Concurrency Limit / Retry with Jitter，入站路由与出站 `HttpClient` 共享）；
- **`unmbt/ciallo-actuator`**（`GET /healthz`、并行聚合 `/readyz`（按 `check_name()` 去重，保留后注册项）、Prometheus/OpenMetrics `/metrics` 含 9 阶段分桶耗时、开发态脱敏诊断）；
- **`unmbt/ciallo-otel`**（W3C `traceparent` 中间件与异步批量 OTLP Exporter）与 **`unmbt/ciallo-queue`**（云边同构 `JobQueue` & `Scheduler`：Native 内存/Redis/Transactional Outbox Postgres Queue ↔ CF Queues & Cron Triggers）；
- **`unmbt/ciallo-mcp`**（根包 `packages/mcp` 三目标零 `stdio`/`signal` 协议核 + 子包 `packages/mcp/stdio` `unmbt/ciallo-mcp/stdio` 生产级 Stdio Server 运行时，详见下方 3.10.1）。

#### 3.10.1 `unmbt/ciallo-mcp` 协议核加固与 `unmbt/ciallo-mcp/stdio` 子包契约（ADR-014）

> **目标与依赖分层（对齐 `packages/orm` 子包范式）**：
> - `packages/mcp`（`unmbt/ciallo-mcp`）：`supported_targets = "-all+native+js+wasm"`，**仅依赖 `unmbt/webstd` 与 `unmbt/ciallo`**，零 `core/async/stdio` / `core/async/signal` 依赖，Cloudflare Workers / Edge / WASI 下零包袱可用；
> - `packages/mcp/stdio`（`unmbt/ciallo-mcp/stdio`）：`supported_targets = "-all+native+js+wasm"`，导入 `moonbitlang/core/async`、`core/async/io`、`core/async/stdio`、`core/async/aqueue`、`core/async/semaphore`，并通过 `#cfg(target = "native")` 条件导入 `moonbitlang/core/async/signal`。其中流抽象入口 **`serve_io(&@io.BinaryReader, &@io.BinaryWriter)`** 在三目标全通（支持 `@io.memory_pipe()` 三目标单测与 JS Node/Bun/Deno 自定义流适配）；进程入口 **`serve_stdio()`** 绑定标准库 `@stdio.stdin`/`@stdio.stdout`（真实 OS/WASI 实现覆盖 `native` 与 `wasm`）。

```moonbit
// --- packages/mcp/stdio/moon.pkg 配置基线 ---
// import {
//   "moonbitlang/core/async",
//   "moonbitlang/core/async/aqueue",
//   "moonbitlang/core/async/io",
//   "moonbitlang/core/async/stdio",
//   "moonbitlang/core/encoding/utf8",
//   "moonbitlang/core/json",
//   "unmbt/webstd/http",
//   "unmbt/ciallo/core",
//   "unmbt/ciallo/runtime",
//   "unmbt/ciallo-mcp" @mcp,
// }
// #cfg(target = "native")
// import {
//   "moonbitlang/core/async/signal",
// }
// supported_targets = "-all+native+js+wasm"
// options(
//   "allow-experimental-packages": [ "moonbitlang/core/async" ],
//   targets: {
//     "signals_native.mbt": [ "native" ],
//     "signals_stub.mbt": [ "js", "wasm" ],
//   },
// )

// --- unmbt/ciallo-mcp (packages/mcp, 根包协议核增补契约) ---
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum McpTransport {
  Stdio
  StreamableHttp
}

/// 路由上下文中区分当前调用来源于 Stdio 子进程还是 Streamable HTTP 的只读 Env 绑定键
declare pub let mcp_transport_key : @runtime.ContextKey[McpTransport]

#derive(Debug, Eq)
pub(all) struct McpFilter {
  prefix : String?
  tags : Array[String]
  exclude_paths : Array[String]
  /// 默认 false：自动跳过无终止语义的 GET SSE/NDJSON 流式订阅路由
  include_streaming : Bool
}

#derive(Debug, Eq)
pub(all) struct McpTool {
  name : String
  title : String?
  description : String
  input_schema : Json
  /// 从 OperationSpec.responses 主 2xx ResponseKind::Json 提取的 MCP outputSchema
  output_schema : Json?
  annotations : ToolAnnotations?
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  meth : @http.Method
  path : String
  param_names : Array[String]
  query_names : Array[String]
  body_is_wrapped : Bool
  /// 包装请求体使用的顶层属性名（默认 `"body"`；与路径/查询参数撞名时依次避让为 `"request_body"`、`"__body1"`…）
  body_wrapper_key : String
  body_fields : Array[String]
  bearer_auth : Bool
  is_streaming : Bool
}

declare pub fn McpServer::from_app(
  app : @core.App,
  info~ : @openapi.OpenApiInfo,
  filter~ : McpFilter = McpFilter::McpFilter(),
  protocol_version~ : String = "2025-06-18",
  max_response_bytes~ : Int64 = 4L * 1024L * 1024L,
) -> McpServer raise @core.AppBuildError

/// 暴露底层 @core.App 供 unmbt/ciallo-mcp/stdio 接管 freeze / start_lifecycles / stop_lifecycles
declare pub fn McpServer::app(self : McpServer) -> @core.App

/// 处理单条 MCP JSON-RPC 2.0 消息（initialize 版本协商 / ping / tools/list / tools/call / server/discover）：
/// - 若调用方未提供带调度器的 exec_ctx（!exec_ctx.has_scheduler()），tools/call 返回前自动执行 exec_ctx.drain_background()
/// - 响应体读取严守 self.max_response_bytes 上限防挂死/OOM
/// - 当 params._meta.progressToken 存在且命中 Body::Stream (SSE/NDJSON) 时，通过 on_notification 实时发射 notifications/progress 并剥离 : ping
declare pub async fn McpServer::handle_jsonrpc(
  self : McpServer,
  message : Json,
  env~ : @runtime.Env = @runtime.Env::Env(),
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
  headers~ : @http.Headers = @http.Headers::Headers(),
  on_notification? : (Json) -> Unit,
) -> Json?

// --- unmbt/ciallo-mcp/stdio (packages/mcp/stdio) ---
#derive(Debug, Eq)
pub(all) struct StdioServerOptions {
  /// 最大并发执行 tools/call 协程数（默认 16，防止打满本地数据库连接池；sem.acquire() 在 Worker 内执行，绝不阻塞 Reader）
  max_concurrency : Int32
  /// 允许登记在 in_flight（执行中 + 等待信号量排队）的最大请求总数（默认 64；超限立即回 -32000 Server overloaded，防 Reader 阻塞与无界内存增长）
  max_pending : Int32
  /// 单条入站 JSON-RPC 行最大字节数（默认 4 MiB，防无换行畸形输入 OOM）
  max_message_bytes : Int32
  /// 单次请求超时时间（毫秒）
  request_timeout_ms : Int32?
  /// 收到 stdin EOF 或 SIGINT/SIGTERM 后的独立有界排空与逆序 stop_lifecycles 超时（毫秒，默认 5000）
  shutdown_timeout_ms : Int32
  /// Native 下是否注册全局 SIGINT/SIGTERM 信号钩子（并行单测传 false）
  install_signal_handlers : Bool
  /// 自动从 Env 读取并桥接为 Authorization: Bearer <token> 的环境变量名（如 "MCP_BEARER_TOKEN"）
  bearer_token_env : String?
}

pub fn StdioServerOptions::StdioServerOptions(
  max_concurrency~ : Int32 = 16,
  max_pending~ : Int32 = 64,
  max_message_bytes~ : Int32 = 4 * 1024 * 1024,
  request_timeout_ms? : Int32,
  shutdown_timeout_ms~ : Int32 = 5000,
  install_signal_handlers~ : Bool = true,
  bearer_token_env? : String,
) -> StdioServerOptions { ... }

/// 基于抽象读写流的 MCP Stdio 运行循环（三目标全通，支持 @io.memory_pipe() 内存确定性单测与 JS 自定义流适配）
declare pub async fn serve_io(
  server : @mcp.McpServer,
  reader : &@io.BinaryReader,
  writer : &@io.BinaryWriter,
  options~ : StdioServerOptions = StdioServerOptions::StdioServerOptions(),
  env~ : @runtime.Env = @runtime.Env::Env(),
  base_headers~ : @http.Headers = @http.Headers::Headers(),
) -> Unit

/// 绑定进程真实 @stdio.stdin / @stdio.stdout 的一键启动入口（native + wasm 真实标准流；native 按需挂载 SIGINT/SIGTERM）
declare pub async fn serve_stdio(
  server : @mcp.McpServer,
  options~ : StdioServerOptions = StdioServerOptions::StdioServerOptions(),
  env~ : @runtime.Env = @runtime.Env::Env(),
  base_headers~ : @http.Headers = @http.Headers::Headers(),
) -> Unit

/// 可选 MCP 协议级日志接收器：实现同步 LogSink，内部非阻塞 try_put 向 outbox 投递 notifications/message
declare pub type McpLogSink
```

**业务侧「HTTP / MCP Stdio 双模单二进制」标准接入范式**（配合同组织 [`unmbt/cac`](../../../cac/README.mbt.md) 的无副作用 `parse(run=false)` 解析 CLI 参数）：

```moonbit
async fn main {
  let cli = @cac.new(name="my-service")
  cli
    .option("--mcp-stdio", "Run as a local MCP Stdio Server")
    .option("-p, --port <port>", "HTTP listen port", default=Json::number(8080.0))
    .help()
    .version("0.1.0")
    |> ignore

  // parse(run=false) 零 stdout 副作用，原生适配 async fn main 与 MCP Stdio 零污染约束
  match cli.parse(run=false) {
    Help(text) | Version(text) => println(text)
    Matched(ctx) => {
      let is_stdio = ctx.bool("mcpStdio") // unmbt/cac 自动将 --mcp-stdio 转为 camelCase
      let port = ctx.int("port").unwrap_or(8080)
      // Stdio 模式下强制使用 StderrSink，根除 stdout 污染！
      let sink : &@ciallo_log.LogSink = if is_stdio {
        @ciallo_log.StderrSink::StderrSink()
      } else {
        @ciallo_log.ConsoleSink::ConsoleSink()
      }
      let app = build_app(logger=@ciallo_log.Logger::Logger(sink~))
      let info = @openapi.OpenApiInfo::OpenApiInfo(title="my-service", version="0.1.0")
      let mcp = @mcp.McpServer::from_app(app, info~)

      if is_stdio {
        @mcp_stdio.serve_stdio(
          mcp,
          options=@mcp_stdio.StdioServerOptions::StdioServerOptions(
            bearer_token_env="MY_APP_TOKEN",
          ),
        )
      } else {
        ignore(mcp.mount_http(app, path="/mcp"))
        @ciallo_native.serve(
          app,
          options=@ciallo_native.NativeServerOptions::NativeServerOptions(port~),
        )
      }
    }
  }
}
```

#### 3.10.2 `unmbt/ciallo-log`（`packages/kit-log`）同步 `StderrSink` 契约（ADR-014）

> `LogSink::write(Self, String) -> Unit` 为同步方法，不得在其中调用异步 `@stdio.stderr.write`。通过目标文件分流实现零事件循环依赖的同步 `stderr` 刷盘：
> - `stderr_native.mbt`（`native`）：轻量 C FFI 封装 `fwrite` + `fflush(stderr)`；
> - `stderr_js.mbt`（`js`）：JS FFI `(line) => console.error(line)`；
> - `stderr_wasm.mbt`（`wasm`）：WASI `fd_write(2, ...)` 或无 `stdout` 污染的安全回退。

```moonbit
// --- unmbt/ciallo-log (packages/kit-log, 增补契约) ---
pub struct StderrSink {}
pub fn StderrSink::StderrSink() -> StderrSink { ... }
pub impl LogSink for StderrSink

/// 便捷构造器：默认绑定 StderrSink，供 MCP Stdio Server 与容器 stderr 日志采集开箱使用
declare pub fn Logger::stderr(
  min_level~ : LogLevel = LogLevel::Info,
  format~ : LogFormat = LogFormat::Jsonl,
  clock~ : &@runtime.Clock = @runtime.FixedClock::FixedClock(),
  extra_sensitive_keys~ : Array[String] = [],
) -> Logger
```

> **`unmbt/ciallo` 根包 `exports.mbt` 门面约定**：`packages/ciallo/exports.mbt` 统一使用新版 `pub using` 零样板重导出（对齐 `unmbt/moonset` 与 `unmbt/clack`）：
> - `pub using @webstd { type UrlError, type Url, type Method, status_reason, type Headers, type CookieOptions, type Cookie, type SameSite, type StreamError, type SseEvent, type TypedSseEvent, type SseDecoder, type NdjsonDecoder, type ByteStream, type Body, type Request, type Response }`
> - `pub using @router { type RouteConflict, type RouteParams, type RouteMatch, type Router }`
> - `pub using @schema { type NoContent, type Nullable, type Base64Bytes, type SchemaRef, type SchemaMeta, type SchemaNode, type ObjectField, type ValidationIssue, type ValidationError, type Page, type CursorPage, trait Schema, schema_of, schema_ref_of, validate_json, coerce_string_map, coerce_query_params, normalize_json }`
> - `pub using @openapi { type OpenApiError, type OpenApiInfo, type ResponseKind, type ResponseSpec, type OperationSpec, type OpenApiDocument, build_document, scalar_html }`
> - `pub using @runtime { type RuntimeError, type ContextKey, type EnvBuilder, type Env, type ExecutionContext, type HealthStatus, type TraceContext, trait KvStore, trait HttpClient, trait Clock, trait Lifecycle, trait HealthCheck, type MemoryKv, type MockHttpClient, type FixedClock }`
> - `pub using @core { type AppBuildError, type HttpError, type ProblemDetails, remote_addr_key, type Scope, type PluginMeta, type LifecyclePhase, type TraceEvent, type TraceSummary, trait FromParam, trait IntoResponse, trait CapabilityBundle, type Context, type RouteOptions, type AppOptions, type App }`
>
> 下游业务模块仅需导入 `"unmbt/ciallo"` 即可通过 `@ciallo.*` 完成跨端开发；需要独立复用 Web 标准的社区项目只需单独导入 `"unmbt/webstd"`；部署入口按平台引入 `"unmbt/ciallo-native"` 或 `"unmbt/ciallo-js"`。

### 3.11 `v0.5` Wave 1 SSR 契约增补（`unmbt/ciallo-ssr` / `unmbt/ciallo-ssr-qjs`）

```moonbit
// --- unmbt/ciallo-ssr (packages/ssr, -all+native+js+wasm) ---
/// 请求级静态资产源注入键（当 SsrBundle 未静态配置 assets 时，允许 Cloudflare Workers 通过 EnvBuilder::bind 绑定 CfAssetsSource）
declare pub let asset_source_key : @runtime.ContextKey[&@static.AssetSource]

/// --target js 专用：内置幂等 AsyncLocalStorage + globalThis.fetch Loopback 自动代理
declare pub fn JsNativeModuleEngine::from_esm_handler(
  handler : JsFetchHandler,
  patch_global_fetch~ : Bool = true,
) -> JsNativeModuleEngine

pub fn SsrBundle::SsrBundle(
  engine~ : &SsrEngine,
  assets? : &@static.AssetSource,
  kv? : &@runtime.KvStore,
  lifecycle? : &@runtime.Lifecycle,
  health_check? : &@runtime.HealthCheck,
  options~ : SsrOptions = SsrOptions::SsrOptions(),
) -> SsrBundle { ... }

// --- unmbt/ciallo-ssr-qjs (packages/ssr-qjs, -all+native) ---
/// 一步挂载 QjsSsrEngine 的 SsrEngine + Lifecycle + HealthCheck
declare pub fn QjsSsrEngine::ssr_bundle(
  self : QjsSsrEngine,
  assets? : &@static.AssetSource,
  kv? : &@runtime.KvStore,
  options~ : @ssr.SsrOptions = @ssr.SsrOptions::SsrOptions(),
) -> @ssr.SsrBundle
```

### 3.12 `v0.5` Wave 2 全栈体验契约增补（`unmbt/ciallo-blob` / `unmbt/ciallo` / `unmbt/ciallo-gen` / `ciallo-qjs-pack`）

```moonbit
// --- unmbt/ciallo-blob (packages/kit-blob, Tier 2, -all+native+js+wasm) ---
#non_exhaustive
#derive(Eq, @debug.Debug)
pub(all) suberror BlobError {
  InvalidKey(String)
  TooLarge(Int64)
  UnsupportedMime(String)
  StorageFailure(String)
}

#derive(Eq, @debug.Debug)
pub(all) struct BlobObject {
  content_type : String
  data : Bytes
}
pub fn BlobObject::BlobObject(content_type~ : String = "application/octet-stream", data~ : Bytes) -> BlobObject { ... }

pub(open) trait BlobStore {
  async fn put(Self, key~ : String, content_type~ : String, data~ : Bytes) -> Unit raise BlobError
  async fn get(Self, key~ : String) -> BlobObject? raise BlobError
  async fn delete(Self, key~ : String) -> Unit raise BlobError
}

declare pub let blob_store_key : @runtime.ContextKey[&BlobStore]
declare pub fn validate_blob_key(key : String) -> Unit raise BlobError
declare pub fn map_blob_error(err : BlobError, trace_id? : String, instance? : String) -> @http.Response
declare pub async fn blob_error_mapper(ctx : @core.Context, err : Error) -> @http.Response?

pub struct MemoryBlobStore { ... }
pub fn MemoryBlobStore::MemoryBlobStore(max_bytes? : Int64) -> MemoryBlobStore { ... }
declare pub fn MemoryBlobStore::len(self : MemoryBlobStore) -> Int32
declare pub fn MemoryBlobStore::contains(self : MemoryBlobStore, key : String) -> Bool
declare pub impl BlobStore for MemoryBlobStore

pub struct FsBlobStore { ... }
pub fn FsBlobStore::FsBlobStore(root_dir~ : String, max_bytes? : Int64) -> FsBlobStore { ... }
declare pub impl BlobStore for FsBlobStore

// --target js 专用（r2_js.mbt）：零 ciallo-js 依赖提取 Cloudflare R2 Bucket
#external
pub type JsR2Bucket
declare pub fn[E] JsR2Bucket::from_env(env : E, key~ : String = "BLOBS") -> JsR2Bucket?
pub struct R2BlobStore { ... }
pub fn R2BlobStore::R2BlobStore(bucket : JsR2Bucket, max_bytes? : Int64) -> R2BlobStore { ... }
declare pub fn[E] R2BlobStore::from_js_env(env : E, key~ : String = "BLOBS", max_bytes? : Int64) -> R2BlobStore?
declare pub impl BlobStore for R2BlobStore

pub struct BlobBundle { ... }
pub fn BlobBundle::BlobBundle(store? : &BlobStore, name~ : String = "ciallo-blob", seed? : String) -> BlobBundle { ... }
declare pub impl @core.CapabilityBundle for BlobBundle
declare pub fn bundle(store : &BlobStore, name~ : String = "ciallo-blob", seed? : String) -> &@core.CapabilityBundle
declare pub fn bundle_per_request(name~ : String = "ciallo-blob", seed? : String) -> &@core.CapabilityBundle

// --- unmbt/ciallo/core (re-exported by unmbt/ciallo) ---
#derive(Debug, Eq)
pub(all) struct OpenApiDocsOptions {
  info : @openapi.OpenApiInfo
  spec_path : String
  docs_path : String
  title : String?
  script_url : String?
  enabled : Bool
}
pub fn OpenApiDocsOptions::OpenApiDocsOptions(
  info~ : @openapi.OpenApiInfo,
  spec_path~ : String = "/openapi.json",
  docs_path~ : String = "/docs",
  title? : String,
  script_url? : String,
  enabled~ : Bool = true,
) -> OpenApiDocsOptions { ... }

pub struct OpenApiDocsBundle { ... }
pub fn OpenApiDocsBundle::OpenApiDocsBundle(
  options~ : OpenApiDocsOptions,
  name~ : String = "ciallo-openapi-docs",
  seed? : String,
) -> OpenApiDocsBundle { ... }
declare pub impl CapabilityBundle for OpenApiDocsBundle

// --- unmbt/ciallo-gen (packages/gen) ---
declare pub fn collect_migration_files(
  entries : Array[(String, String)],
) -> Array[@migrate.MigrationFile] raise GenError
declare pub fn generate_migrations_embed_source(
  migrations : Array[@migrate.MigrationFile],
  fn_name~ : String = "app_migrations",
  migrate_alias~ : String = "migrate",
) -> String raise GenError
```

### 3.13 `v0.5` Wave 3 全栈体验契约增补（`unmbt/ciallo-gen` Eden TS 运行时与 `js/` 独立 pnpm Workspace）

```moonbit
// --- unmbt/ciallo-gen (packages/gen) ---
// `with_runtime~ : Bool = false` keeps default generated TypeScript SDK byte-identical;
// when `true` (or CLI `--with-runtime`), emits RFC 9457 guards (`isProblemDetails`,
// `parseProblemDetails`, `readProblemDetails`, `isCialloHttpError`), `readBrowserCookie`,
// CSRF & `onRequest`/`onResponse` hooks on `ClientOptions`, `createCialloClient`,
// and `createSsrFetch({ baseUrl, getCookie, defaultHeaders, fetch })`.
declare pub fn generate_eden_ts(
  openapi_json : Json,
  with_runtime~ : Bool = false,
) -> String raise GenError
```

- **`js/` 独立 pnpm Workspace（[ADR-020](../decisions/020-js-companion-workspace-and-v05-wave3.md)）**：
  - `js/vite-plugin-ciallo`（`@unmbt/vite-plugin-ciallo`）：导出 `cialloWintertcShims(options?)`、`cialloBundleSsrReact(options?)`、`cialloVinext(options?)`，peerDependency `vite >= 6.0.0`，零运行时依赖；
  - `js/ciallo-testing`（`@unmbt/ciallo-testing`）：导出 `createD1Shim`、`applyMigrationsToD1Shim`、`createMemoryR2Bucket`、`createStaticAssetsShim`、`CookieClient`、`pickFreePort`、`withSpawnedServer`、`removeWithRetry`，基于 Node.js 22.5+ 内置 `node:sqlite`/`node:fs`/`node:net` 零外部运行时依赖运行。

### 3.14 `v0.5` Round 2 全栈 DX 深化契约增补（`ciallo-gen` / `ciallo-security` / `ciallo/core` / `ciallo-ssr` / `@unmbt/ciallo-cli`）

```moonbit
// --- unmbt/ciallo-gen (packages/gen) ---
// `generate_eden_ts(..., with_runtime=true)` further emits:
// - `ApiResult<T> = { ok: true; status: number; data: T } | { ok: false; status: number; problem: ProblemDetails }`
// - `client.safe.<op>(...)` returning `Promise<ApiResult<...>>` (capturing CialloHttpError and network errors into ProblemDetails)
// - `ClientOptions.csrfEndpoint` + `ClientOptions.csrfTokenField` (default "csrf_token") with concurrent-deduplicated auto-fetch & cache
// - `client.setCachedCsrfToken(token: string | null)`
// - `FormData` / binary `RequestBodySpec` and non-JSON/binary `2xx` responses returning `Promise<Response>` (no forced `resp.json()`)
// `with_runtime=false` remains byte-identical for existing JSON/void/SSE/NDJSON schemas.

// --- unmbt/ciallo-security (packages/kit-security, -all+native+js+wasm) ---
// CsrfOptions extends with backwards-compatible cookie attributes:
//   cookie_secure~ : Bool = false
//   cookie_same_site~ : @http.SameSite = @http.SameSite::Lax
pub struct CsrfIssuer { ... }
declare pub let csrf_issuer_key : @runtime.ContextKey[CsrfIssuer]
declare pub fn ensure_csrf(
  ctx : @core.Context,
  force_rotate~ : Bool = false,
) -> String raise @core.HttpError
declare pub fn rotate_csrf(ctx : @core.Context) -> String raise @core.HttpError
declare pub fn derive_session_key(raw : BytesView) -> @config.Secret[Bytes]
declare pub fn host_cookie_name(base : String, secure~ : Bool) -> String

// --- unmbt/ciallo/core (re-exported by unmbt/ciallo) ---
#derive(Eq, @debug.Debug)
pub(all) struct UploadedFile {
  field_name : String
  file_name : String
  content_type : String
  data : Bytes
}

#callsite(autofill(loc))
pub fn Context::require_param(
  self : Context,
  name : StringView,
  loc~ : SourceLoc,
) -> String raise HttpError { ... }

#callsite(autofill(loc))
pub async fn Context::read_uploaded_file(
  self : Context,
  field~ : String = "file",
  fallback_any_file~ : Bool = true,
  default_file_name~ : String = "upload.bin",
  max_bytes~ : Int64 = 10_485_760L,
  max_parts~ : Int32 = 8,
  loc~ : SourceLoc,
) -> UploadedFile raise HttpError { ... }

declare pub fn Context::attachment_response(
  self : Context,
  filename~ : String,
  content_type~ : String = "application/octet-stream",
  data~ : Bytes,
  inline_disposition~ : Bool = false,
) -> @http.Response

declare pub fn[T] require_key_guard(
  key : @runtime.ContextKey[T],
  cache_control? : String,
  local_only~ : Bool = false,
) -> EarlyHook

// --- unmbt/ciallo-ssr (packages/ssr, -all+native+js+wasm) ---
pub struct MockSsrEngine { ... }
declare pub fn MockSsrEngine::from_fn(
  name~ : String = "mock-ssr",
  handler : async (@http.Request, SsrRenderContext) -> @http.Response raise SsrError,
) -> MockSsrEngine
declare pub fn MockSsrEngine::static_html(
  html : String,
  status~ : Int32 = 200,
  name~ : String = "mock-ssr",
) -> MockSsrEngine
declare pub impl SsrEngine for MockSsrEngine
```

- **`js/ciallo-cli`（`@unmbt/ciallo-cli`，[ADR-021](../decisions/021-cli-orchestration-and-npm-release.md)）**：零运行时依赖轻量化全栈任务编排 CLI（`ciallo gen [--check]` / `ciallo build <native|js|cf> [--check]`），统一解析本地/环境变量/`moonx` 工具链并配套独立 `.github/workflows/npm-release.yml` 自动化发版流水线。

### 3.15 `v0.5` Round 3 企业级与流式代理契约增补（Wave 1 & Wave 3–5，[ADR-023](../decisions/023-stateful-token-session-and-enterprise-guards.md) / [ADR-024](../decisions/024-cron-runner-and-distributed-lock.md) / [ADR-025](../decisions/025-streaming-blob-and-http-proxy-runtime.md)）

```moonbit
// --- unmbt/webstd/http (Tier 0, 四目标纯核) ---
#derive(Eq, @debug.Debug)
pub(all) struct ByteRange {
  start : Int64
  end : Int64
}
pub fn ByteRange::ByteRange(start~ : Int64, end~ : Int64) -> ByteRange { ... }
declare pub fn ByteRange::length(self : ByteRange) -> Int64
declare pub fn ByteRange::to_range_header(self : ByteRange) -> String
declare pub fn ByteRange::to_content_range_header(self : ByteRange, total_size : Int64) -> String

#non_exhaustive
#derive(Eq, @debug.Debug)
pub(all) enum RangeResult {
  None
  Single(ByteRange)
  Unsatisfiable
}
declare pub fn parse_byte_range(header : StringView, total_size : Int64) -> RangeResult
declare pub fn filter_hop_by_hop_headers(headers : Headers, extra_strip? : Array[String]) -> Headers

// --- unmbt/ciallo/runtime (Tier 1, -all+native+js+wasm) ---
#derive(Eq, @debug.Debug)
pub(all) struct HttpSendOptions {
  follow_redirects : Bool
  stream_response : Bool
  total_timeout_ms : Int32?
  idle_read_timeout_ms : Int32?
  max_response_bytes : Int64?
  decompress : Bool
}
pub fn HttpSendOptions::HttpSendOptions(
  follow_redirects? : Bool,
  stream_response? : Bool,
  total_timeout_ms? : Int32,
  idle_read_timeout_ms? : Int32,
  max_response_bytes? : Int64,
  decompress? : Bool,
) -> HttpSendOptions { ... }
// HttpClient trait 新增默认方法（NativeHttpClient 与 FetchHttpClient 全链路真流式实现）：
//   async fn send_with_options(Self, @http.Request, HttpSendOptions) -> @http.Response raise RuntimeError = _

// --- unmbt/ciallo/core (Tier 1, -all+native+js+wasm) ---
declare pub fn Context::etag_matches(self : Context, etag : StringView) -> Bool
declare pub fn Context::stream_file_response(
  self : Context,
  stream~ : @http.ByteStream?,
  total_size~ : Int64,
  content_type? : String,
  filename? : String,
  inline_disposition? : Bool,
  etag? : String,
  cache_control? : String,
  range? : @http.ByteRange,
  unsatisfiable? : Bool,
) -> @http.Response

// --- unmbt/ciallo-security (packages/kit-security, -all+native+js+wasm, ADR-023) ---
// SecurityError 新增 StorageFailure(String)；CorsOptions 新增 reject_disallowed_preflight / allow_localhost_any_port
#non_exhaustive
#derive(Eq, @debug.Debug)
pub(all) enum ConcurrentLoginPolicy {
  MultiDevice
  SingleDevice
  MaxDevices(Int32)
}

#derive(Eq, @debug.Debug, @json.FromJson, @json.ToJson)
pub(all) struct TokenSessionRecord {
  token_id : String
  subject : String
  roles : Array[String]
  permissions : Array[String]
  revision : Int64
  issued_at_ms : Int64
  expires_at_ms : Int64
  last_active_ms : Int64
  metadata : Map[String, @json.Json]
}

pub struct TokenSessionManager { ... }
pub fn TokenSessionManager::TokenSessionManager(
  kv~ : &@runtime.KvStore,
  clock? : &@runtime.Clock,
  key_prefix? : String,
  ttl_secs? : Int32,
  sliding_ttl? : Bool,
  refresh_throttle_ms? : Int64,
  concurrent_policy? : ConcurrentLoginPolicy,
  token_bytes? : Int32,
  token_generator? : () -> Bytes,
) -> TokenSessionManager { ... }
declare pub async fn TokenSessionManager::issue(
  self : TokenSessionManager,
  subject~ : String,
  roles? : Array[String],
  permissions? : Array[String],
  revision? : Int64,
  metadata? : Map[String, @json.Json],
  ttl_secs? : Int32,
) -> (String, TokenSessionRecord) raise SecurityError
declare pub async fn TokenSessionManager::verify(self : TokenSessionManager, token : StringView) -> TokenSessionRecord? raise SecurityError
declare pub async fn TokenSessionManager::revoke(self : TokenSessionManager, token : StringView) -> Unit raise SecurityError
declare pub async fn TokenSessionManager::revoke_token_id(self : TokenSessionManager, token_id : StringView) -> Unit raise SecurityError
declare pub async fn TokenSessionManager::revoke_subject(self : TokenSessionManager, subject : StringView) -> Unit raise SecurityError
declare pub async fn TokenSessionManager::grant_safe_token(self : TokenSessionManager, token_id : StringView, scope~ : String, ttl_secs~ : Int32) -> Unit raise SecurityError
declare pub async fn TokenSessionManager::consume_safe_token(self : TokenSessionManager, token_id : StringView, scope~ : String) -> Bool raise SecurityError

declare pub let token_session_key : @runtime.ContextKey[TokenSessionRecord]
declare pub let token_session_manager_key : @runtime.ContextKey[TokenSessionManager]
pub struct TokenSessionBundle { ... }
pub fn TokenSessionBundle::TokenSessionBundle(
  manager~ : TokenSessionManager,
  fallback_headers? : Array[String],
  allow_authorization_header? : Bool,
  permission_loader? : async (String, Int64) -> Array[String]?,
) -> TokenSessionBundle { ... }
declare pub impl @core.CapabilityBundle for TokenSessionBundle
declare pub fn require_authenticated() -> async (@core.Context) -> @http.Response?
declare pub fn require_permission(perm : String) -> async (@core.Context) -> @http.Response?
declare pub fn require_any_permission(perms : Array[String]) -> async (@core.Context) -> @http.Response?
declare pub fn require_all_permissions(perms : Array[String]) -> async (@core.Context) -> @http.Response?
declare pub fn require_safe_once(scope~ : String, manager? : TokenSessionManager) -> async (@core.Context) -> @http.Response?

pub struct AeadKeyRing { ... }
pub fn AeadKeyRing::AeadKeyRing(
  primary_key_id~ : String,
  primary_key~ : @config.Secret[Bytes],
  legacy_keys? : Map[String, @config.Secret[Bytes]],
  nonce_generator? : () -> Bytes,
) -> AeadKeyRing raise SecurityError { ... }
declare pub fn AeadKeyRing::from_keys(primary_key_id~ : String, keys~ : Map[String, @config.Secret[Bytes]], nonce_generator? : () -> Bytes) -> AeadKeyRing raise SecurityError
declare pub fn AeadKeyRing::encrypt(self : AeadKeyRing, plaintext : BytesView, aad? : BytesView, nonce? : BytesView) -> String raise SecurityError
declare pub fn AeadKeyRing::decrypt(self : AeadKeyRing, envelope : StringView, aad? : BytesView) -> Bytes raise SecurityError
declare pub fn AeadKeyRing::encrypt_text(self : AeadKeyRing, plaintext : StringView, aad? : StringView, nonce? : BytesView) -> String raise SecurityError
declare pub fn AeadKeyRing::decrypt_text(self : AeadKeyRing, envelope : StringView, aad? : StringView) -> String raise SecurityError
declare pub fn AeadKeyRing::rotate(self : AeadKeyRing, new_key_id~ : String, new_key~ : @config.Secret[Bytes]) -> AeadKeyRing raise SecurityError
declare pub fn AeadKeyRing::needs_reencrypt(self : AeadKeyRing, envelope : StringView) -> Bool raise SecurityError
declare pub fn AeadKeyRing::reencrypt(self : AeadKeyRing, envelope : StringView, aad? : BytesView, nonce? : BytesView) -> String raise SecurityError
declare pub fn AeadKeyRing::envelope_key_id(envelope : StringView) -> String raise SecurityError
declare pub fn mask_keep(s : StringView, head~ : Int32, tail~ : Int32, mask_char? : Char) -> String
declare pub fn mask_phone(s : StringView, mask_char? : Char) -> String
declare pub fn mask_id_card(s : StringView, mask_char? : Char) -> String
declare pub fn mask_email(s : StringView, mask_char? : Char) -> String
declare pub fn mask_bank_card(s : StringView, mask_char? : Char) -> String
declare pub fn mask_name(s : StringView, mask_char? : Char) -> String
declare pub fn set_wasm_entropy_source(gen : (Int32) -> Bytes) -> Unit

// --- unmbt/ciallo-resilience (packages/kit-resilience, -all+native+js+wasm, ADR-023) ---
declare pub fn default_concurrency_bypass(ctx : @core.Context) -> Bool
declare pub fn concurrency_limit_guard(
  limiter : ConcurrencyLimiter,
  bypass? : (@core.Context) -> Bool,
) -> async (@core.Context, async (@core.Context) -> @http.Response) -> @http.Response
declare pub fn repeat_submit_guard(
  kv~ : &@runtime.KvStore,
  interval_ms? : Int32,
  key_builder? : async (@core.Context) -> String,
  key_prefix? : String,
  status? : Int32,
  fail_open? : Bool,
) -> async (@core.Context) -> @http.Response?

// --- unmbt/ciallo-config (packages/kit-config, 四目标) ---
declare pub fn parse_dotenv(text : StringView) -> Map[String, String] raise ConfigError
declare pub fn ConfigLoader::with_dotenv(self : ConfigLoader, text : StringView, prefix? : String) -> ConfigLoader raise ConfigError

// --- unmbt/ciallo-queue (packages/kit-queue, -all+native+js+wasm, ADR-024) ---
declare pub fn CronExpr::parse_with_seconds(raw : StringView) -> CronExpr raise QueueError
declare pub fn CronExpr::has_seconds(self : CronExpr) -> Bool
declare pub fn CronExpr::next_run_ms(self : CronExpr, after_ms~ : Int64, tz_offset_mins? : Int32) -> Int64?
declare pub fn CronExpr::next_n_runs_ms(self : CronExpr, after_ms~ : Int64, count~ : Int32, tz_offset_mins? : Int32) -> Array[Int64]

#non_exhaustive
#derive(Eq, @debug.Debug)
pub(all) enum CronTriggerKind { Scheduled; Manual }
#non_exhaustive
#derive(Eq, @debug.Debug)
pub(all) enum CronJobStatus { Succeeded; Failed(String); SkippedLock; SkippedConcurrent; SkippedStopping }
pub struct CronLockGuard { ... }
pub fn CronLockGuard::CronLockGuard(release : async () -> Unit) -> CronLockGuard { ... }
declare pub async fn CronLockGuard::release(self : CronLockGuard) -> Unit
pub struct CronRunner { ... }
pub fn CronRunner::CronRunner(
  name? : String,
  clock? : &@runtime.Clock,
  max_concurrent_jobs? : Int32,
  shutdown_drain_ms? : Int32,
  on_acquire_lock? : async (CronJobContext) -> CronLockGuard?,
  on_job_start? : async (CronJobContext) -> Unit,
  on_job_finish? : async (CronJobFinishEvent) -> Unit,
) -> CronRunner { ... }
declare pub fn CronRunner::register(self : CronRunner, spec : CronJobSpec) -> CronRunner
declare pub fn CronRunner::schedule(self : CronRunner, id~ : String, name? : String, cron~ : StringView, tz_offset_mins? : Int32, paused? : Bool, disallow_concurrent? : Bool, handler : async (CronJobContext) -> Unit) -> CronRunner raise QueueError
declare pub fn CronRunner::upsert_job(self : CronRunner, spec : CronJobSpec) -> Unit
declare pub fn CronRunner::remove_job(self : CronRunner, id : StringView) -> Bool
declare pub fn CronRunner::pause_job(self : CronRunner, id : StringView) -> Bool
declare pub fn CronRunner::resume_job(self : CronRunner, id : StringView) -> Bool
declare pub async fn CronRunner::trigger_now(self : CronRunner, id : StringView) -> CronJobStatus raise QueueError
declare pub impl @runtime.Lifecycle for CronRunner

// --- unmbt/ciallo-blob (packages/kit-blob, -all+native+js+wasm, ADR-025) ---
#derive(Eq, @debug.Debug)
pub(all) struct BlobMeta {
  content_type : String
  size : Int64
  etag : String?
  last_modified_ms : Int64?
}
// BlobStore trait 向后兼容新增默认方法：head / put_stream / get_stream(key~, range?)
declare pub let blob_registry_key : @runtime.ContextKey[BlobRegistry]
pub struct S3Config { ... }
pub struct S3BlobStore { ... }
pub fn S3BlobStore::from_config(client~ : &@runtime.HttpClient, config~ : S3Config, clock? : &@runtime.Clock) -> S3BlobStore { ... }
declare pub impl BlobStore for S3BlobStore
pub struct BlobRegistry { ... }
declare pub fn BlobRegistry::register(self : BlobRegistry, instance_id~ : String, store : &BlobStore, is_default? : Bool) -> BlobRegistry
declare pub fn BlobRegistry::set_default(self : BlobRegistry, instance_id : StringView) -> Unit raise BlobError
declare pub fn BlobRegistry::resolve(self : BlobRegistry, instance_id? : String) -> &BlobStore raise BlobError
declare pub impl BlobStore for BlobRegistry

// --- unmbt/ciallo-compress/codec (四目标纯核，根包重导出, ADR-025) ---
pub struct InflateStreamDecoder { ... }
pub fn InflateStreamDecoder::InflateStreamDecoder(max_output_bytes? : Int32, max_ratio? : Int32, chunk_size? : Int32) -> InflateStreamDecoder { ... }
declare pub fn InflateStreamDecoder::push(self : InflateStreamDecoder, chunk : BytesView) -> Array[Bytes] raise CompressError
declare pub fn InflateStreamDecoder::finish(self : InflateStreamDecoder) -> Unit raise CompressError
declare pub fn InflateStreamDecoder::reset(self : InflateStreamDecoder) -> Unit
declare pub fn InflateStreamDecoder::is_finished(self : InflateStreamDecoder) -> Bool
declare pub fn InflateStreamDecoder::total_in(self : InflateStreamDecoder) -> Int64
declare pub fn InflateStreamDecoder::total_out(self : InflateStreamDecoder) -> Int64
```

- **`unmbt/ciallo-gen` & `@unmbt/ciallo-cli`（Wave 1）**：`schema_gen` 支持 Struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` 与字段级 `#ciallo.rename(...)` 同步生成 `Schema`/`ToJson`/`FromJson`；`eden --target ts --with-runtime` 导出 `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`、OpenAPI Tag 分组命名空间、`getAuthToken`、`filterQueryValue`、`timeoutMs`、`meta`、`onError` 与 `shouldRetry`；`@unmbt/ciallo-cli` 支持多应用 Monorepo `apps` 配置、`gen.eden` 数组目标与 `--app <name>` 过滤。

### 3.16 `v0.5` Round 4 Wave 2 契约增补（[ADR-026](../decisions/026-adapter-serve-options-and-trust-proxy.md)）

```moonbit
// --- unmbt/ciallo/core (packages/ciallo/core, 根包与双端适配器重导出 TrustProxyOptions/ProxyHeaderStrategy) ---
declare pub fn Context::client_ip(self : Context) -> String?
declare pub fn App::configure(self : App, f : (App) -> Unit raise AppBuildError) -> App raise AppBuildError
declare pub fn App::post_no_content(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context) -> Unit) -> App raise AppBuildError
declare pub fn App::put_no_content(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context) -> Unit) -> App raise AppBuildError
declare pub fn App::patch_no_content(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context) -> Unit) -> App raise AppBuildError
declare pub fn App::delete_no_content(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context) -> Unit) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema] App::post_no_content_typed(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context, Req) -> Unit) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema] App::put_no_content_typed(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context, Req) -> Unit) -> App raise AppBuildError
declare pub fn[Req : FromJson + @schema.Schema] App::patch_no_content_typed(self : App, path : StringView, options~ : RouteOptions = RouteOptions::RouteOptions(), handler : async (Context, Req) -> Unit) -> App raise AppBuildError
// App::guard_group 新增可选参数 tags? : Array[String]，按顺序去重合并至子路由 OpenAPI tags

#non_exhaustive
#derive(Debug, Eq)
pub(all) enum ProxyHeaderStrategy { XForwardedOnly; ForwardedOnly; ForwardedThenXForwarded }

#derive(Debug, Eq)
pub(all) struct TrustProxyOptions {
  enabled : Bool
  strategy : ProxyHeaderStrategy
  trusted_cidrs : Array[String]
  trusted_hops : Int32
  real_ip_header : String?
}

// --- unmbt/ciallo-security (packages/kit-security, -all+native+js+wasm) ---
// PasswordHasher 新增默认方法 fn hash_password_auto(Self, password : StringView) -> String raise SecurityError = _（16 字节 CSPRNG 盐）
pub struct JsonSanitizer { ... }
pub fn JsonSanitizer::JsonSanitizer(max_depth? : Int32, redacted_placeholder? : String, truncated_placeholder? : String, truncated_suffix? : String, extra_redact_keys? : Array[String], mask_char? : Char) -> JsonSanitizer { ... }
declare pub fn JsonSanitizer::sanitize_value(self : JsonSanitizer, val : Json) -> Json
declare pub fn JsonSanitizer::sanitize_text(self : JsonSanitizer, raw : StringView, max_len? : Int32) -> String
declare pub fn JsonSanitizer::sanitize_query(self : JsonSanitizer, raw_query : StringView) -> Json?
declare pub fn truncate_codepoints(raw : StringView, max_len : Int32, suffix? : StringView) -> String
declare pub fn sanitize_json_value(val : Json, max_depth? : Int32) -> Json
declare pub fn sanitize_json_text(raw : StringView, max_len? : Int32) -> String
declare pub fn sanitize_query_string(raw_query : StringView) -> Json?

// --- unmbt/ciallo-native & unmbt/ciallo-js 对称环境/文件 I/O 与统一 serve ---
declare pub fn read_process_env() -> Map[String, String]
declare pub async fn read_optional_text_file(path : StringView) -> String? raise @runtime.RuntimeError
// NativeServerOptions / JsServeOptions / to_fetch_handler / to_fetch_handler_with_ws 统一使用 proxy : TrustProxyOptions
// @ciallo_js.serve(app, options~ : JsServeOptions = ..., env_mapper?, on_listen?) -> JsHttpServer
```

> 注：Round 6 命名收敛——原 `post_no_content_unit` 已并入无 body 的 `post_no_content`；带 `Req` body 的 `post_no_content` / `put_no_content` / `patch_no_content` 更名为 `*_no_content_typed`；详见 §3.20 与 [ADR-028](../decisions/028-v05-round6-release-closeout.md)。

### 3.17 `v0.5` Round 4 Wave 3 契约增补（[ADR-021 §5](../decisions/021-cli-orchestration-and-npm-release.md#5-修订补充v05-round-4-wave-3--task-09--task-11)）

- **`unmbt/ciallo-gen`（`eden --target ts --with-runtime`，`generate_eden_ts` 签名不变）**：
  - 导出 `RawRequestInit`（扩展 `RequestOptions`，含 `query?` / `body?` / `contentType?` / `credentials?`），并在 `createClient` 返回对象上暴露 `raw(method: string, path: string, init?: RawRequestInit): Promise<Response>`，100% 复用 `getAuthToken`、`filterQueryValue`、`timeoutMs`、`maxRetries`、`shouldRetry`（含 403 重放）、CSRF 注入、`onRequest`/`onResponse`/`onError` 与 `ReadableStream` 非重放保护；同时将 `raw` 纳入 `used_names` 保留键以防与 OpenAPI `operationId` 冲突（冲突时重命名为 `rawOp`）。
  - 导出 `extractProblemDetails(input: unknown): ProblemDetails | null`、`extractProblemMessage(input: unknown, fallback?: string): string` 与 `parseContentDispositionFilename(headerValue: string | null | undefined): string | null`（兼容 RFC 5987 `filename*` 与传统 `filename`）。
  - `with_runtime=false` 精简模式保持不变，不输出上述运行时符号。
  - *P2 评估结论*：零依赖伴生包 `@unmbt/ciallo-client` 与 `--split-by-tag` 涉及独立的 npm 包发版协调及 `ciallo-gen eden -o` 从单文件向目录契约的扩展，延后至 `v0.5` 后续迭代单独决策，不阻塞本轮 Round 4。
- **`@unmbt/ciallo-cli`（`js/ciallo-cli`，零运行时依赖，Node `>=22.5.0`）**：
  - `GenConfig.migrations` 支持单对象或数组；`GenConfig.schemas` 支持 `{ dir?, glob?, outputSuffix? }` 自动发现 `#ciallo.schema` 源文件并与 `{ input, output }` 混用；补接 `gen.orm` 与 `gen.wire`（含 `--check`）。
  - 新增 `ciallo dev [--app <name>] [--target native|js] [--no-gen] [--openapi] [--debounce <ms>] [--clear] [--config <path>]` 及 `DevConfig`（`target`/`watch`/`ignore`/`debounceMs`/`drainTimeoutMs`/`env`/`args`/`targetDir`），配套 `ciallo check`、`ciallo doctor`、`ciallo init`。

### 3.18 `v0.5` Round 4 Wave 4 契约增补（[ADR-027](../decisions/027-distributed-lock-contract-and-kv-cas.md)）

```moonbit
// --- unmbt/ciallo/runtime (packages/ciallo/runtime, 根包重导出, -all+native+js+wasm) ---
// KvStore 新增默认方法：
//   async fn compare_and_swap(Self, key : StringView, expected : StringView, new_value : StringView, ttl_sec? : Int32) -> Bool raise RuntimeError = _
//   async fn expire_if_equals(Self, key : StringView, expected : StringView, ttl_sec : Int32) -> Bool raise RuntimeError = _

pub(open) trait DistributedLockLease {
  fn key(Self) -> String
  fn owner_token(Self) -> String
  fn is_released(Self) -> Bool
  async fn extend_ttl(Self, ttl_ms~ : Int64) -> Bool raise RuntimeError
  async fn release(Self) -> Bool raise RuntimeError
}

pub(open) trait DistributedLock {
  async fn try_acquire(Self, key~ : StringView, ttl_ms~ : Int64) -> &DistributedLockLease? raise RuntimeError
}

pub struct KvDistributedLock { ... }
pub fn KvDistributedLock::KvDistributedLock(kv : &KvStore, key_prefix~ : String = "", clock~ : &Clock = SystemClock::SystemClock(), seed? : UInt64) -> KvDistributedLock { ... }
declare pub impl DistributedLock for KvDistributedLock
pub struct KvDistributedLockLease { ... }
declare pub impl DistributedLockLease for KvDistributedLockLease

declare pub async fn acquire_distributed_lock(lock : &DistributedLock, key~ : StringView, ttl_ms~ : Int64, wait_timeout_ms~ : Int32, poll_interval_ms? : Int32) -> &DistributedLockLease? raise RuntimeError
declare pub async fn[T] with_distributed_lock(lock : &DistributedLock, key~ : StringView, ttl_ms~ : Int64, release_timeout_ms~ : Int32 = 5_000, f : async (&DistributedLockLease) -> T) -> T?

// --- unmbt/ciallo-queue (packages/kit-queue, -all+native+js+wasm) ---
declare pub fn CronExpr::parse_auto(expr : StringView) -> CronExpr raise QueueError
// CronLockGuard::CronLockGuard(release : async () -> Unit, extend_fn? : async () -> Bool) -> CronLockGuard
declare pub fn CronLockGuard::from_lease(lease : &@runtime.DistributedLockLease, ttl_ms~ : Int64) -> CronLockGuard
declare pub async fn CronLockGuard::extend_ttl(self : CronLockGuard) -> Bool
// CronRunner::CronRunner 新增可选参数 lock_renew_interval_ms? : Int32
```

### 3.19 `v0.5` Round 4 Wave 5 契约增补（`unmbt/ciallo/schema` 代码生成运行时辅助，`TASK-15`）

为降低 `ciallo-gen schema` 产物的样板膨胀比（尤其是 `#ciallo.serde(rename_all=...)` 场景），在 `unmbt/ciallo/schema`（全四目标）新增 9 个零反射小型运行时辅助：

```moonbit
// --- unmbt/ciallo/schema (packages/ciallo/schema, -all+native+js+wasm+wasm-gc) ---
declare pub fn[T : Schema] field_of(name : String, _proxy : T?, required? : Bool, description? : String) -> ObjectField
declare pub fn[T : Schema] lazy_schema_ref(default_id : String, _proxy : T?) -> SchemaNode
declare pub fn with_visiting_flag(flag : @ref.Ref[Bool], check : () -> Bool) -> Bool
declare pub fn with_visiting_key(visiting : Map[String, Bool], key : String, check : () -> Bool) -> Bool
declare pub fn[T : ToJson] set_opt_json(obj : Map[String, @json.Json], key : String, value : T?) -> Unit
declare pub fn expect_json_object(json : @json.Json, path : @json.DecodeContext, type_name : String) -> Map[String, @json.Json] raise @json.JsonDecodeError
declare pub fn[T : @json.FromJson] req_json_field(obj : Map[String, @json.Json], key : String, path : @json.DecodeContext) -> T raise @json.JsonDecodeError
declare pub fn[T : @json.FromJson] opt_json_field(obj : Map[String, @json.Json], key : String, path : @json.DecodeContext) -> T? raise @json.JsonDecodeError
declare pub fn[T : @json.FromJson] opt_nullable_json_field(obj : Map[String, @json.Json], key : String, path : @json.DecodeContext) -> T? raise @json.JsonDecodeError
```

### 3.20 `v0.5` Round 6 发版收口契约增补（[ADR-028](../decisions/028-v05-round6-release-closeout.md)）

```moonbit
// --- unmbt/ciallo/openapi & unmbt/ciallo/core ---
// 新增 Bearer 安全需求便捷构造器（根包通过 pub using @openapi 重导出）
declare pub fn bearer_security(
  scheme_name~ : String = "bearerAuth",
  bearer_format? : String,
) -> @openapi.SecurityRequirement

// OperationSpec / RouteOptions 移除 bearer_auth，security 成为唯一认证声明来源
// AppBuildError 新增专用变体
//   OpenApi(error~ : @openapi.OpenApiError)
//   MissingLifecycleDependency(lifecycle~ : String, dependency~ : String, loc~ : SourceLoc?)

// Context 新增只读请求局部访问器（不回退 providers / Env）
declare pub fn[T] Context::get_local(self : Context, key : @runtime.ContextKey[T]) -> T?
// BlobBundle / OrmBundle 在 Stage 2 on_parse 检查 get_local 后将每请求 Env 绑定（R2 / D1）播种进 locals
// （on_parse 可经 guard_group（含无 prefix）干净传播）；OrmBundle 在 around 阶段对生效 Db 注入
// traceparent / route / actor_id，路由级 before_handle 显式 ctx.set(db_key, ...) 的局部覆盖同样会被注入

// unmbt/ciallo-mcp/protocol：McpTool 新增 body_wrapper_key : String（必填字段）
//   - 可选 requestBody（required=false）始终包装为可选顶层 body 属性且不进入 required
//   - 与路径/查询参数撞名时依次避让为 request_body、__body1…，服务端 tools/call 依据 tool.body_wrapper_key 取参
pub(all) struct McpTool {
  title : String?
  annotations : ToolAnnotations?
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  body_is_wrapped : Bool
  body_wrapper_key : String
  body_fields : Array[String]
  bearer_auth : Bool
  is_streaming : Bool
}

// 路由构造器命名收敛：
//   delete_typed_opt_body / delete_no_content_opt_body（可选 body DELETE，body_schema 走 Stage 3 可选校验）
//   post_no_content_typed / put_no_content_typed / patch_no_content_typed（强类型 body -> 204）
//   post_no_content / put_no_content / patch_no_content / delete_no_content（无 body -> 204）

// --- unmbt/ciallo-native & unmbt/ciallo-js ---
declare pub fn native_http_client(
  timeout_ms~ : Int32 = 30_000,
  follow_redirects~ : Bool = true,
  max_response_bytes~ : Int64 = 16_777_216L,
  max_redirects~ : Int32 = 5,
  max_idle_per_origin~ : Int32 = 16,
  idle_timeout_ms~ : Int64 = 60_000L,
) -> NativeHttpClient

declare pub fn fetch_http_client(
  timeout_ms~ : Int32 = 30_000,
  follow_redirects~ : Bool = true,
  max_redirects~ : Int32 = 5,
  max_response_bytes~ : Int64 = 16_777_216L,
) -> FetchHttpClient

// --- unmbt/ciallo-static-cf（packages/kit-static-cf，supported_targets = "-all+js"）---
pub struct CfAssetsSource {
  fetcher : @ciallo_js.JsFetcher
}
pub fn CfAssetsSource::CfAssetsSource(@ciallo_js.JsFetcher) -> CfAssetsSource { ... }
pub fn CfAssetsSource::from_js_env(
  env : @ciallo_js.JsEnv,
  key~ : String = "ASSETS",
) -> CfAssetsSource?
pub impl @static.AssetSource for CfAssetsSource

// `unmbt/ciallo-js` 与 `unmbt/ciallo-static` 互不依赖；`unmbt/ciallo-static-cf` 单独依赖二者
```

- **Context 查找链统一**：`Context::get` / `require` / `get_state` / `state` 统一走 `locals -> providers -> env`；新增 `Context::get_local` 仅读 `locals`（不回退），`require_key_guard` 移除空置 `include_providers` 并提供 `local_only~ : Bool = false`（`true` 时仅查 `ctx.get_local`）。
- **Env 绑定播种与 ORM 上下文注入**：`BlobBundle` / `OrmBundle` 在 Stage 2 `on_parse(scope=Global)` 用 `get_local` 检查后把请求级 `Env` 绑定播种进 `locals`（`on_parse` 可经含无 prefix 的 `guard_group` 传播）；`OrmBundle` 在 around 阶段（所有 `before_handle` 之后）对生效 `Db` 注入 `traceparent` / `route` / `actor_id`（含路由级显式 local 覆盖）；`LogBundle::after_response` 亦通过 `get_local` 优先使用请求局部自定义 logger。
- **MCP 可选 body 导出**：`export_mcp_tools` 将 `requestBody.required=false` 的 body 统一包装为可选顶层属性且不进入 `required`，撞名时按 `body -> request_body -> __bodyN` 避让并通过 `McpTool.body_wrapper_key` 告知服务端输入映射。
- **Extractor 错误契约**：`param_as` / `query_as` / `json_as` / `json_as_opt` / `bytes` / `text` / `json` / `json_opt` 对外统一 `raise HttpError`（参数/Query 校验失败 422，畸形 JSON 400，Content-Type 不符 415）。
- **可选 body Stage 3 校验**：`STAGE_BODY_OPTIONAL`（`0x2000U`）纳入 `STAGE_TRANSFORM_ANY`（`0x203EU`）；非法可选 body 在 `BeforeHandle` 之前返回 422。
- **`TestClient` 受控错误**：`get` / `delete` / `post_json` / `put_json` / `patch_json` / `ws` 移除 `abort()`，非法路径以 `raise Error` 传播受控错误（非法 URL 时为 `@url.UrlError`）。
- **CLI 非零退出**：`ciallo-migrate` 与 `ciallo-qjs-pack` 错误路径改为 `stderr` 输出 + `@env.exit(1)`。
- **Eden TS 运行时资源化**：`packages/gen/eden_ts_runtime.mbt` 以 `#|` 原始多行字符串集中维护静态 TS 运行时（`eden_ts_stream_helpers` / `eden_ts_runtime_prologue`），生成输出保持字节级一致。

### 3.21 `v0.6` 契约增补（[ADR-029](../decisions/029-v8-ssr-engine-and-wintertc-shared-layer.md) + `CfKvStore` + `HttpClient` 装饰器 + MySQL CLI）

```moonbit
// --- unmbt/ciallo-js（packages/adapter-js, supported_targets = "-all+js"）---
#external
pub type JsKvNamespace

pub struct CfKvStore { ... }
pub fn CfKvStore::CfKvStore(ns : JsKvNamespace) -> CfKvStore { ... }
declare pub fn CfKvStore::from_env(env : JsEnv, key~ : String = "KV") -> CfKvStore?
declare pub fn JsEnv::get_kv(self : JsEnv, key : String) -> CfKvStore?
declare pub impl @runtime.KvStore for CfKvStore
// 注：正值 ttl_sec < 60 按 Cloudflare KV API 限制钳位为 60s；ttl_sec <= 0 删除键；
// supports_atomic_cas 保持 false（CF KV 为最终一致性存储，不用于原子分布式锁）

// --- HttpClient 装饰器与 WASI 客户端全选项转发 ---
// ResilientHttpClient（unmbt/ciallo-resilience）与 TracingHttpClient（unmbt/ciallo-otel）
// 均显式实现 @runtime.HttpClient::{send, send_no_redirect, send_with_options}，完整保留
// follow_redirects / stream_response / total_timeout_ms / idle_read_timeout_ms /
// max_response_bytes / decompress / on_redirect。
// WasiHttpClient（unmbt/ciallo-wasi）显式实现 send_no_redirect 与 send_with_options
// （映射 total_timeout_ms / idle_read_timeout_ms 至 WASI request-options，并强制执行
// max_response_bytes / stream_response / decompress）。

// --- unmbt/ciallo-blob（packages/kit-blob, --target js）---
// R2BlobStore::get_stream 直连 R2ObjectBody.body (ReadableStream) + Range 下推与
// ByteStream::with_cleanup 取消回收（无 .body 时回退 arrayBuffer() 分块流）。

// --- unmbt/ciallo-ssr-wintertc & unmbt/ciallo-ssr-v8（ADR-029）---
// packages/ssr-wintertc 提供引擎无关两阶段 WinterTC JS Bootstrap、OS CSPRNG 桩、
// URL 解析与并发 SubFetch 桥接；packages/ssr-v8 独立工作区提供 V8 15.9 JIT SSR 引擎
// （Heap Snapshot / ESM Code Cache / 原生 .ts / ICU Intl / WebAssembly / AsyncLocalStorage）。
```
