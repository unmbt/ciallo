# ADR-021: 统一全栈任务编排 CLI（`@unmbt/ciallo-cli`）与 `js/` 伴生 npm 包自动化发版治理

- **状态**：Accepted
- **日期**：2026-12-12
- **关联规划**：原 `docs/v05-fullstack-dx-plan.md`（Round 2 `TASK-06`，已完成并归档至 [`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)）

## 1. 背景

在 [ADR-020](./020-js-companion-workspace-and-v05-wave3.md) 建立独立 `js/` pnpm workspace（`@unmbt/vite-plugin-ciallo`、`@unmbt/ciallo-testing`）后，下游全栈应用（如 `unmbt/flow-board`）在工程交付链路中仍面临两类耦合：

1. **构建与契约脚本重复与路径硬编码**：下游不得不维护 `scripts/{gen-contracts,build-native,build-js,build-cf}.mjs` 4 份高度相似的跨平台脚本，重复处理 Windows `spawnSync` 适配并硬编码同级 `../ciallo/_build/...` 下的 `ciallo-gen.wasm` 与 `ciallo-qjs-pack` 二进制路径；
2. **npm 伴生包缺少自动化发布工作流**：当前仓库仅有 `.github/workflows/moonset-release.yml` 负责向 `mooncakes.io` 发布 MoonBit 模块，`js/` 下的 `@unmbt/*` 伴生包无法按标准标签自动构建、验证、带 provenance 推送至 npmjs，阻碍下游脱离同级 `../ciallo` 仓库独立运行。

## 2. 决策

### 2.1 在 `js/ciallo-cli` 新增 `@unmbt/ciallo-cli` 轻量编排器

- 纳入 `js/pnpm-workspace.yaml` 统一治理，零第三方运行时依赖（仅使用 Node.js 22+ 内置 `node:child_process`/`node:fs`/`node:module`/`node:path`/`node:url`），编译为纯 ESM TypeScript 产物并暴露 `bin: { "ciallo": "dist/cli.js" }`。
- **跨平台工具链自动解析（脱离硬编码 `../ciallo`）**：
  - `ciallo-gen` 解析优先级：`--ciallo-gen-wasm` / `CIALLO_GEN_WASM` → 本地 `cialloRoot`（`--ciallo-root` / `CIALLO_ROOT` / 同级 `../ciallo`）最新已构建或自动构建的 `ciallo-gen.wasm`（经 `moonrun` 执行）→ `moonx unmbt/ciallo-gen/cmd/ciallo-gen[@version]` 兜底；
  - `ciallo-qjs-pack` 解析优先级：`--qjs-pack-bin` / `CIALLO_QJS_PACK` → 本地 `cialloRoot` 下与当前操作系统匹配的已构建或自动构建 Native 可执行文件（Windows 仅 `.exe`，POSIX 仅无后缀）→ `PATH` 中的 `ciallo-qjs-pack`。
- **声明式配置（`ciallo.config.json`）驱动两大核心子命令**：
  - `ciallo gen [--check]`：按序串联 `migrate embed` → `schema`（多入口）→ OpenAPI 导出测试（`moon test <pkg>`）→ `eden --target ts|mbt [--with-runtime]`，在 `--check` 下无副作用校验所有生成产物零漂移；
  - `ciallo build <native|js|cf> [--check] [--skip-frontend]`：按锁文件自动探测前端包管理器（`pnpm`/`bun`/`npm`）执行前端构建 → `native` 目标触发联合 `ciallo-qjs-pack`（`--check` 仅校验不改写）→ `moon build --release --deny-warn`。

### 2.2 新增独立 `.github/workflows/npm-release.yml`

- 严格遵守 ADR-020 物理隔离原则：与 `.github/workflows/moonset-release.yml` 完全解耦，**绝不触碰** `moon.work` 与 `.moonset/release-state.json`。
- 触发条件：`js-v*` Git Tag 推送（正式发布）或 `workflow_dispatch`（默认 `dry_run: true` 防误发）。
- 执行门禁：`pnpm --dir js install --frozen-lockfile` → `pnpm --dir js -r build` → `pnpm --dir js -r typecheck` → `pnpm --dir js -r test` → Tag 与 workspace 包版本一致性核对 → `pnpm --dir js -r publish --access public --no-git-checks --provenance`（使用 `id-token: write` 生成 npm provenance 证明，预发布版本自动附加 `--tag next`，`dry_run=true` 在独立步骤运行且不暴露 `NPM_TOKEN`）。

## 3. 后果与约束

- CI（`ci.yml` 的 `js-workspace` 矩阵）自动覆盖 `@unmbt/ciallo-cli` 的 `build` / `typecheck` / `test`（Ubuntu + Windows 双平台）；
- `.github/workflows/npm-release.yml` 纳入 `scripts/lint-workflows.mbtx` 与 `actionlint` 门禁，严禁在 `run:` 块中直接插值 `${{ inputs.* }}` 或 `${{ github.event.* }}`。

## 4. 修订补充（v0.5 Round 3 / `TASK-03`：多应用 Monorepo 编排）

- 在保持单应用顶层 `gen` / `build` 配置 100% 向后兼容的前提下，扩展 `CialloConfig` 支持 `apps?: Record<string, CialloAppConfig>`，以及 `gen.eden` 支持单对象或 `EdenGenConfig[]` 多目标数组输出；
- `ciallo gen` 与 `ciallo build <native|js|cf>` 统一支持 `--app <name>` 按应用过滤执行；未指定 `--app` 时按声明顺序编排全部配置应用，`ciallo gen --check` 覆盖所有已配置应用的迁移嵌入、Schema、OpenAPI 与 Eden 产物漂移校验。

## 5. 修订补充（v0.5 Round 4 Wave 3 / `TASK-09` & `TASK-11`）

### 5.1 `ciallo gen` 配置扩展（`TASK-09`）

- **`gen.migrations` 数组化**：扩展为 `MigrationsGenConfig | MigrationsGenConfig[]`（向后兼容单对象，非空校验），消除多方言迁移（如 MySQL + SQLite）被迫拆散在不同配置块的问题。
- **`gen.schemas` 目录/Glob 自动发现**：在保留 `{ input, output }` 显式项的同时，支持 `{ dir?, glob?, outputSuffix? }` 自动发现项（至少指定 `dir` 或 `glob`，默认后缀 `.schema.gen.mbt`）；零第三方依赖递归扫描 `*.mbt`（跳过 `_build*`/`.mooncakes`/`node_modules`/`target*`/`.git`/`dist`），排除 `*.gen.mbt`/`*.orm_gen.mbt`/`*.wire_gen.mbt`/`*_test.mbt`/`*_wbtest.mbt`，仅命中包含 `#ciallo.schema` 的源文件，按规范路径排序并按绝对输入路径去重（显式项优先）。
- **`gen.orm` 与 `gen.wire` 接入**：补接单对象或数组形式的 `orm: { input, output }` 与 `wire: { pkgDir, output }`，统一透传 `--check` 漂移校验，执行顺序为 `migrations` → `schemas` → `orm` → `wire` → `openapiTestPkg` → `eden`。

### 5.2 `ciallo dev` 零依赖热重启与配套子命令（`TASK-11`）

- **不套壳 `moon build --watch`**：为在编译前按变更类型插队运行增量 `ciallo-gen`（`schema` / `migrate embed` / `orm` / `wire`）并支持 `.env*` 免编译重启，`ciallo dev` 统一调度单次 `moon build <pkg> --target <native|js> --output-json --target-dir <targetDir>`，从 stdout JSON `artifact` 消息（`$message_type === "artifact"`）精确读取产物路径。
- **零运行时依赖监听与 6 级变更分类**：基于 Node `>=22.5.0` 原生 `node:fs` `watch(dir, { recursive: true })`，自动从 `ciallo.config.json` + `moon.work` `members` + `.env*` 推导并裁剪冗余监听目录；自动忽略构建目录、测试文件、`*.mbti` 及所有生成器产出路径以杜绝死循环。
- **产物隔离与 Windows 影子 `.exe`**：默认使用 `--target-dir _build-dev` 与正式 `_build` 隔离；Native 目标将产物复制为 `_build-dev/.run/<app>-<seq>.exe`（POSIX 无后缀）运行，编译期间旧进程继续服务，停旧并**等待 `close`** 后再切换新副本并清理旧副本；JS 目标直接 `spawn(process.execPath, [artifact])`。
- **可中断单飞队列与跨平台进程树清理**：`runner.ts` 新增异步 `spawnManaged`；防抖（默认 `150ms`）合并变更并在 `moon build` 阶段中止过时构建（`ciallo-gen` 写文件阶段等待完成）；首次构建失败不退出 CLI；POSIX 使用 `detached: true` 按进程组 `-pid` 发送 `SIGTERM` → 超时 `SIGKILL`，Windows 直接拉起（不包 `cmd.exe`）并在超时后以 `taskkill /PID <pid> /T /F` 兜底；子进程自动注入 `CIALLO_DEV=1`；支持 TTY 快捷键 `r`（重启）/ `g`（全量 `gen`）/ `c`（清屏）/ `q`（退出）。
- **配套子命令**：补齐 `ciallo check`（`gen --check` + `moon fmt --check` + `moon check --deny-warn`）、`ciallo doctor`（环境与配置诊断）与 `ciallo init`（最小配置模板脚手架）。
