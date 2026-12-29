# ADR-019: `v0.5` Wave 2 — Tier 2 可写对象存储微包 `unmbt/ciallo-blob` 与全栈代码生成 / OpenAPI 体验收敛

- **状态**：Accepted
- **日期**：2026-12-10
- **关联规划**：原 `docs/v05-fullstack-dx-plan.md`（`TASK-07`..`TASK-10`，已完成并归档至 [`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)）

## 1. 背景

在 `unmbt/flow-board` 与 `examples/fullstack-vinext` 等全栈项目落地过程中，除 Wave 1 已收口的 SSR/ORM/D1/SQLite 底座胶水外，仍存在四类与具体业务无关、但每个全栈应用都会重复编写的基础设施样板：

1. **三端对象/附件存储重复实现**：框架虽有 `KvStore` 与只读 `AssetSource`（`unmbt/ciallo-static`），但缺乏可写二进制附件存储抽象，导致下游在 Native（`@fs`）、JS（`node:fs/promises`）、Cloudflare Workers（R2）与单测（Memory）重复实现四套存储与路径校验；
2. **SQL 迁移单一事实源缺失**：Cloudflare `wrangler d1 migrations apply` 依赖目录中的实体 `.sql` 文件，而 Native 单二进制部署需要将迁移 SQL 编入 MoonBit 源码；手工拷贝极易造成双端漂移；
3. **OpenAPI + Scalar 路由挂载样板与顺序陷阱**：下游反复手写 `/openapi.json` + `/docs` 路由与 `hide_from_openapi=true`，且若在路由全部挂载前调用 `app.openapi_document(info)` 易漏扫路由；
4. **Native SSR 单二进制打包拆分为两次 CLI 调用**：`ciallo-qjs-pack` 需分别执行 ESM 与 `--assets-only` 两次命令打包服务端与客户端产物。

## 2. 决策

### 2.1 新增独立 Tier 2 微包 `packages/kit-blob`（`unmbt/ciallo-blob`）

- **分层与依赖守卫**：`unmbt/ciallo-blob` 归属 Tier 2 `ciallo-kit` 微包集群，仅依赖 `unmbt/webstd` 与 `unmbt/ciallo`，**绝不反向进入 Tier 0/1 根核**，也**不依赖 `unmbt/ciallo-js`**（`R2BlobStore::from_js_env` 采用与 `driver-d1::D1Database::from_env` 一致的结构化零依赖 JS 对象提取）。
- **目标矩阵**：`supported_targets = "-all+native+js+wasm"`。通过目标文件分流提供统一 `FsBlobStore`（Native `@fs` / JS `node:fs/promises` / Wasm 显式返回 `StorageFailure`），JS 目标额外提供 `JsR2Bucket` 与 `R2BlobStore`。
- **安全边界与防碰撞布局**：
  - `validate_blob_key` 严格拒绝空键、前导/尾随 `/`、空段 `//`、`.` / `..`、`\`、`:`、NUL 与 ASCII 控制字符；
  - `FsBlobStore` 将数据与 Content-Type 元数据隔离存储在 `<root>/data/<key>` 与 `<root>/meta/<key>.ct`，彻底避免用户键以 `.ct` 结尾时与 sidecar 发生文件碰撞；并在 Native/JS 读写删前执行 `realpath` 与根前缀包含校验（兼容 Windows 大小写与路径分隔符）阻止符号链接逃逸；
  - `BlobBundle` 同时支持单例 `&BlobStore` 与请求级 `EnvBuilder::bind(blob_store_key, store)`（Cloudflare Workers R2）双模注入，并全局注册 `blob_error_mapper` 将 `BlobError` 映射为标准 RFC 9457 响应（`InvalidKey -> 400`、`TooLarge -> 413`、`UnsupportedMime -> 415`、`StorageFailure -> 500`）。

### 2.2 `ciallo-gen migrate embed` 离线 SQL 嵌入代码生成

- 在 `unmbt/ciallo-gen` 增加纯函数 `collect_migration_files` 与 `generate_migrations_embed_source`，并在 `ciallo-gen migrate` 子命令下新增 `embed`（`--dir`、`-o/--out`、`--fn-name`、`--migrate-alias`、`--check`）。
- 同时兼容 Wrangler 单文件（`<version>_<name>.sql`）与双文件（`<version>_<name>.up.sql` + 可选 `.down.sql`）规范，检测重复版本号与孤立 `.down.sql` 并按版本号确定性排序。
- 使用 MoonBit `#|` 多行原始字符串字面量生成代码，产出零手改直接通过 `moon fmt --check` 与 `moon check --deny-warn`，并支持 `--check` 接入 CI 防漂移门禁。

### 2.3 `unmbt/ciallo` 内置 `OpenApiDocsBundle`（懒生成缓存）

- 在 `packages/ciallo/core` 实现 `OpenApiDocsOptions` 与 `OpenApiDocsBundle`（实现 `CapabilityBundle`），并在根门面 `packages/ciallo/exports.mbt` 重导出（保持 `packages/ciallo/openapi` 仍为五目标纯零异步包）。
- `OpenApiDocsBundle::install` 在 `enabled=false` 时直接空操作返回；启用时注册 `hide_from_openapi=true` 的 `GET <spec_path>` 与 `GET <docs_path>` 路由。
- `/openapi.json` 处理器利用 `ctx.app` 在**首次请求时懒生成 `ctx.app.openapi_document(info)` 并缓存 UTF-8 字节**，彻底消除 `use_bundle` 与业务路由/`app.mount` 的注册顺序陷阱。

### 2.4 `ciallo-qjs-pack` 单命令联合打包模式

- 在 100% 保持既有 `--dir` / `--out` / `--assets-only` 兼容的前提下，新增联合模式参数 `--server-dir`、`--client-dir`、`--out-dir`（默认产出 `<out-dir>/qjs_bundle.gen.mbt`、`<out-dir>/qjs_bundle.gen.c`、`<out-dir>/assets.gen.mbt`），支持 `--c-prefix`、`--entry`、`--server-fn`、`--assets-fn`、`--qjs-alias`、`--static-alias`、`--min-gzip-bytes`、`--no-gzip` 与 `--check` 三文件幂等防漂移校验。

## 3. 后果与约束

- `moon.work` 新增 `./packages/kit-blob`，公开模块数由 32 增至 33，受 `moonset` 统一发版治理；
- 下游业务仓（如 `flow-board`）可直接删除 `fs_blob_store.mbt` / `js_fs_blob_store.mbt` / `r2_blob_store.mbt`、手工 `migrations.mbt`、手写 `/openapi.json` + `/docs` 样板及二次 `ciallo-qjs-pack` 调用脚本。
