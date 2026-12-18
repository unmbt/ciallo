# `@unmbt/ciallo-cli`

Zero-dependency cross-platform fullstack codegen, hot-restart dev runner, and multi-target build orchestrator CLI for [`unmbt/ciallo`](https://github.com/unmbt/ciallo) (requires Node.js `>=22.5.0`).

## Commands

```bash
# Run migrations embed -> schema gen -> orm -> wire -> OpenAPI snapshot test -> Eden TS/MBT SDK gen
ciallo gen [--app <name>] [--check] [--config ciallo.config.json] [--ciallo-root ../ciallo]

# Build frontend -> optional QuickJS-NG bundle pack (native) -> moon build --release --deny-warn
ciallo build <native|js|cf> [--app <name>] [--check] [--skip-frontend] [--config ciallo.config.json]

# Zero-dependency watch / incremental gen / build / restart loop (TTY: r=restart, g=gen, c=clear, q=quit)
ciallo dev [--app <name>] [--target native|js] [--no-gen] [--openapi] [--debounce 150] [--clear]

# Quality gate: gen --check + moon fmt --check + moon check --deny-warn
ciallo check [--app <name>] [--config ciallo.config.json]

# Verify node / moon / pnpm / ciallo-gen and ciallo.config.json
ciallo doctor [--config ciallo.config.json]

# Scaffold minimal ciallo.config.json and cmd/server entrypoint
ciallo init [--force]
```

## Configuration (`ciallo.config.json`)

```json
{
  "frontendDir": "frontend",
  "gen": {
    "migrations": [
      {
        "dir": "migrations/mysql",
        "out": "packages/repo/migrations_mysql.gen.mbt",
        "fnName": "mysql_migrations",
        "migrateAlias": "migrate"
      }
    ],
    "schemas": [
      { "input": "packages/contract/dto.mbt", "output": "packages/contract/dto.schema.gen.mbt" },
      { "dir": "packages/contract", "glob": "dto_*.mbt" }
    ],
    "orm": { "input": "packages/repo/models.mbt", "output": "packages/repo/models.orm_gen.mbt" },
    "wire": { "pkgDir": "packages/repo", "output": "packages/repo/providers.wire_gen.mbt" },
    "openapiTestPkg": "packages/app",
    "eden": {
      "from": "openapi.json",
      "out": "frontend/lib/api.client.ts",
      "target": "ts",
      "withRuntime": true
    }
  },
  "build": {
    "native": {
      "pkg": "cmd/server-native",
      "qjsPack": {
        "serverDir": "frontend/dist/server",
        "clientDir": "frontend/dist/client",
        "outDir": "cmd/server-native",
        "entry": "/index.js",
        "cPrefix": "app_qjs"
      }
    },
    "js": { "pkg": "cmd/server-js" },
    "cf": { "pkg": "cmd/worker-cf" }
  },
  "dev": {
    "target": "native",
    "watch": ["packages/shared"],
    "ignore": ["**/*.snap"],
    "debounceMs": 150,
    "drainTimeoutMs": 3000,
    "targetDir": "_build-dev",
    "env": { "APP_ENV": "development" }
  }
}
```
