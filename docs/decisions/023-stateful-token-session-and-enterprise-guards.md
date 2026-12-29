# ADR-023: 有状态 Token 会话、细粒度权限守卫与企业级安全原语（`AeadKeyRing` / 脱敏 / CORS 增强）

- **状态**：Accepted
- **日期**：2026-12-17
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（v0.5 Round 3 Wave 3：`TASK-07`、`TASK-08` 安全子项）

## 1. 背景

`unmbt/ciallo-security` 已提供无状态 JWT（HS256 / EdDSA / ES256 / RS256 + JWKS SingleFlight）、PASETO v4.local、ChaCha20-Poly1305 加密 Cookie Session、CSRF、Helmet、CORS 与基础 RBAC（`require_roles` / `require_any_role`）/ ABAC（`require_policy`）能力。但在企业管理后台、多端运维平台与代理网关等场景下，仍存在四类典型缺口：

1. **有状态 Token 会话与即时失效**：无状态 JWT 与客户端加密 Cookie 难以实现主动踢人下线、禁用账号全端即时失效、单端互踢/设备上限以及自定义兼容认证头（如 `satoken`）；
2. **细粒度权限点与高危操作二级校验**：仅有角色守卫，缺少面向 `"module:resource:action"` 权限点的统一守卫、按 `(subject, revision)` 实时加载权限的回调机制，以及高危操作前的一次性二级安全校验原语（需返回可被前端精准识别的 `403` RFC 9457 `ProblemDetails`）；
3. **开发态 CORS 本地端口通配与非法预检显式拒止**：开发期前端端口浮动（如 `http://localhost:5173`、`http://127.0.0.1:4173`）需要安全的精确回环主机通配，同时生产环境需要对非白名单 `OPTIONS` 预检直接返回 `403`；
4. **多密钥轮换信封加密与展示级脱敏**：业务配置密钥/共享 Token 落库需要开箱即用的多 `keyId` AEAD 密钥环与自描述版本信封，且前端展示层需要 Unicode 码点安全的部分掩码纯函数（避免按 UTF-16 截断 emoji 或生僻字代理对）。

## 2. 决策

### 2.1 基于 `&@runtime.KvStore` 的有状态 Token 会话（绝不反向依赖 `ciallo-redis`）

- 在 `packages/kit-security` 新增 `TokenSessionRecord`（`#derive(Eq, @debug.Debug, @json.FromJson, @json.ToJson)`），包含 `token_id`、`subject`、`roles`、`permissions`、`revision`、`issued_at_ms`、`expires_at_ms`、`last_active_ms`、`metadata : Map[String, @json.Json]`。
- `TokenSessionManager` 仅面向抽象 `&@runtime.KvStore` 与 `&@runtime.Clock` 编程，天然兼容 `@runtime.MemoryKv` 与下游 `RedisKvStore`：
  - **高熵不透明令牌与哈希键隔离**：`issue` 使用跨平台 CSPRNG（默认 32 字节 256-bit 随机熵，经 Base64URL 编码；支持注入 `token_generator` 适配 Wasm/确定性测试）签发原始令牌；KV 仅以 `SHA-256(raw_token)`（十六进制摘要，同时作为非敏感 `token_id`）为键存储会话记录，防止 KV 泄露直接劫持会话；
  - **主索引与全端踢人**：维护 `subject -> [(token_hash, expires_at_ms)]` 索引，支持 `revoke(token)` 单端登出、`revoke_token_id(token_id)` 按 ID 踢下线、`revoke_subject(subject)` 一键吊销该用户全部端会话，并借过期时间戳自动清理失效项；
  - **并发登录策略（`ConcurrentLoginPolicy`）**：支持 `MultiDevice`（默认多端共存）、`SingleDevice`（单端互踢，签发新令牌时吊销该 `subject` 旧会话）与 `MaxDevices(Int32)`（按签发顺序淘汰超出上限的最旧活跃会话）；
  - **节流滑动续期**：`verify` 开启 `sliding_ttl` 时，仅当 `now_ms - last_active_ms >= refresh_throttle_ms` 才刷新 `last_active_ms`、`expires_at_ms` 与 KV TTL，避免每次请求产生写放大；
  - **一次性二级安全校验（SafeAuth）**：`grant_safe_token(token_id, scope~, ttl_secs~)` 与 `consume_safe_token(token_id, scope~)` 借 `@runtime.KvStore::delete_if_equals` 实现严格原子的单次消费与防重放（对 `scope` 做 SHA-256 哈希防止键分隔符碰撞）。

### 2.2 `TokenSessionBundle` 与细粒度权限/二级校验守卫

- 定义 `pub let token_session_key : @runtime.ContextKey[TokenSessionRecord]`（缺失状态码 `401`）与 `pub let token_session_manager_key : @runtime.ContextKey[TokenSessionManager]`（缺失状态码 `500`）。
- `TokenSessionBundle` 实现 `@core.CapabilityBundle`：
  - 注册 `token_session_manager_key` 供业务路由与守卫获取；
  - 在 Stage 3（`Transform`）全局挂钩，按顺序从 `Authorization: Bearer <token>` 与可配置回退头（如 `["satoken"]`）提取令牌并校验；校验失败不写入 `token_session_key`（不污染上下文，公开路由放行，受保护路由统一由守卫返回 `401`）；
  - 支持可选实时权限加载回调 `permission_loader : async (String, Int64) -> Array[String]?`（按 `(subject, revision)` 加载最新权限并即时覆盖当前请求上下文，回调返回 `None` 沿用快照，抛错则拒绝认证）。
- 新增守卫并保持与既有 `AuthPrincipal` 兼容：
  - `require_authenticated()`：接受 `token_session_key` 或 `principal_key`，缺失返 `401`；
  - `require_permission(perm)`、`require_any_permission(perms)`、`require_all_permissions(perms)`：支持精确匹配与段级通配（`*`、`*:*:*`、`<prefix>:*`），未登录返 `401`，缺权返 `403`；
  - `require_safe_once(scope~, manager?)`：消费当前会话在 `scope` 下的一次性安全凭证，未通过时返回标准 `403` RFC 9457 `ProblemDetails`，携带 `code: "SAFE_AUTH_REQUIRED"` 与 `scope` 扩展字段；
  - 既有 `require_roles` / `require_any_role` 向后兼容扩展为在 `principal_key` 缺失时自动回退读取 `token_session_key.roles`。

### 2.3 `CorsOptions` / `mount_cors` 增强

- `CorsOptions` 向后兼容新增两个默认 `false` 的字段：
  - `reject_disallowed_preflight : Bool = false`：开启后对携带非白名单 `Origin` 的 `OPTIONS` 预检请求直接返回 `403 Forbidden`（不附带 `Access-Control-Allow-Origin`）；
  - `allow_localhost_any_port : Bool = false`：开启后精确匹配 `http(s)://localhost`、`http(s)://localhost:<1..65535>`、`http(s)://127.0.0.1` 与 `http(s)://127.0.0.1:<1..65535>`，拒绝 `localhost.evil.com`、非数字/越界端口、路径后缀等绕过形态；同时支持在 `allowed_origins` 中显式配置 `http(s)://localhost:[*]` 与 `http(s)://127.0.0.1:[*]` 模式，命中时精确回显 `Origin` 并追加 `Vary: Origin`（安全兼容 `allow_credentials=true`）。

### 2.4 `AeadKeyRing` 多密钥轮换信封与 Unicode 码点安全脱敏

- **`AeadKeyRing`**：
  - 封装主加密密钥（`primary_key_id` + `@config.Secret[Bytes]`）与历史解密密钥表，强制校验 `key_id` 非空且不含 `:`/空白/控制字符，所有密钥长度严格为 32 字节；
  - 底层复用 `unmbt/webstd/crypto` 的 `chacha20_poly1305_encrypt` / `decrypt`，每次加密使用 96-bit（12 字节）CSPRNG nonce（支持 Wasm `set_wasm_entropy_source` 或自定义 `nonce_generator`），输出自描述信封 `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>`；
  - 将信封头 `v1:<key_id>\x00` 与调用方 `aad` 组合为认证关联数据，防止跨版本、跨 `key_id` 与跨实体密文替换，提供 `rotate`、`needs_reencrypt` 与 `reencrypt` 平滑轮换辅助。
- **Unicode 安全展示脱敏**：
  - 提供纯函数 `mask_keep(s, head~, tail~, mask_char?)`、`mask_phone`、`mask_id_card`、`mask_email`、`mask_bank_card`、`mask_name`，统一按 Unicode 标量值（`Char` 码点）切片与计数，严禁按 UTF-16 code unit 切片，杜绝截断 emoji 与 CJK 扩展生僻字代理对。

## 3. 后果与约束

- `unmbt/ciallo-security` 保持 Tier 1 定位，**绝不依赖** `unmbt/ciallo-redis` 或任何外部异步包，完整支持 `native`、`js`（Node.js / Bun / Edge）与 `wasm` 三目标；
- `SecurityError`（`#non_exhaustive`）新增 `StorageFailure(String)` 变体承载底层 `KvStore` 异常，不破坏既有调用方匹配；
- Wasm 目标无内置宿主 CSPRNG，生产环境通过 `set_wasm_entropy_source` 或显式 `token_generator` / `nonce_generator` 注入熵源。
