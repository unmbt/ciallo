# ciallo 下一版本（v0.6.0）规划

> 定位：记录 `v0.5.0` 已发布后不宜在 `v0.5.x` 中引入的 Breaking API 清理与包边界调整，供下一 Breaking 版本统一收口。

---

## 1. Breaking API 清理

### 1.1 `require_key_guard` 移除或语义化 `include_providers` 参数（已完成）

- **现状**：`packages/ciallo/core/guards.mbt` 中的 `require_key_guard(key, cache_control?, include_providers~ : Bool = false)` 第一行直接 `ignore(include_providers)`；`v0.5.0`（见 `ADR-028`）为保持源码兼容将其保留为占位参数，实际恒走 `ctx.get(key)`（`locals -> providers -> env`）。
- **问题**：调用方若显式传入 `include_providers=false`，意图仅检查请求级 `locals`（避免被 `app.provide` 绕过），行为会静默违背预期。
- **目标动作**（二选一，在下一个 Breaking 版本落地）：
  1. **直接移除** `include_providers` 参数（推荐，与 `ctx.get` / `ctx.require` 统一查找链保持一致）；若需仅校验请求级本地状态，可显式提供 `local_only~ : Bool = false` 并走 `ctx.get_local(key)`。
  2. 同步更新 `packages/ciallo/core/pkg.generated.mbti`、`packages/ciallo/pkg.generated.mbti`、`docs/spec/architecture-and-contracts.md` 与 `ADR-028` 迁移说明。
- **验收**：`require_key_guard` 不再存在被忽略的布尔参数；新增覆盖请求级 `locals` 与 `app.provide` 行为边界的单元测试。

---

## 2. 包边界与依赖面收口

### 2.1 评估拆分 `ciallo-static` 的 Cloudflare 子包（解除对 `ciallo-js` 的顶层依赖）（已完成）

- **现状**：`v0.5.0` 解耦 `adapter-js -> ciallo-static` 后，四目标模块 `unmbt/ciallo-static`（`native+js+wasm+wasm-gc`）在 `packages/kit-static/moon.mod` 顶层引入了 `supported_targets = "-all+js"` 的 `unmbt/ciallo-js@0.5.0`，仅供子包 `packages/kit-static/cf`（`CfAssetsSource`）使用。
- **影响**：虽然无循环依赖且 `moonset` 发版拓扑顺序已验证正常（`ciallo-js` 先于 `ciallo-static` 发布），但纯 Native / Wasm 下游引入 `ciallo-static` 时仍会将 `js-only` 的 `ciallo-js` 拉入依赖树。
- **目标动作**：
  - 将 `packages/kit-static/cf` 拆分为独立 `js-only` 包 `unmbt/ciallo-static-cf`（依赖 `unmbt/ciallo-static` 与 `unmbt/ciallo-js`），使 `unmbt/ciallo-static` 恢复纯粹的多目标核心包（仅依赖 `webstd` + `ciallo`）。
  - 同步更新 `.changeset/config.json`、`scripts/run-bun-tests.mbtx`、`.github/workflows/ci.yml` 与相关示例/文档导入路径。
- **验收**：`packages/kit-static/moon.mod` 不再依赖 `unmbt/ciallo-js`；Native / Wasm / JS / Bun 全目标 CI 与 `moonset publish --dry-run` 拓扑验证通过。

---

## 3. 发版与版本治理调整

### 3.1 移除 `.changeset/config.json` 的全仓 34 包 `linked` 联动组（已完成）

- **现状**：Round 6 为将 34 个公开包统一收口到 `0.5.0`，在 `.changeset/config.json` 中把全部 34 个包放入了同一个 `linked` 组。
- **问题**：虽然 `linked` 不会强迫无变更的包空发，但会导致跨包版本号跳跃（例如某包发布 `0.5.1` 或 `0.6.0` 后，同组其他包即使只做小修也会被迫跳号，尤其影响 `unmbt/webstd`、`unmbt/ciallo-id` 等稳定底层包）。
- **目标动作**：
  - 将 `.changeset/config.json` 的 `"linked"` 清空为 `[]`（推荐，各包按真实 semver 独立演进；大版本对齐时通过 changeset 统一 bump），或按需仅保留最小核心组（如 `[["unmbt/ciallo", "unmbt/ciallo-native", "unmbt/ciallo-js", "unmbt/ciallo-wasi"]]`）。
  - 同步更新 `docs/spec/architecture-and-contracts.md` 与 `docs/spec/data-suite-contracts.md` 中的版本策略说明。
- **验收**：单个边缘包（如 `ciallo-js`、`driver-*`）发 `patch` 时，不再引发无关包的版本号跳跃；`moonset version` 与 `moonset publish --dry-run` 规划结果符合预期。

