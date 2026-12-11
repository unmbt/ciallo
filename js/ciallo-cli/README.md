# `@unmbt/ciallo-cli`

Cross-platform fullstack contract codegen and multi-target build orchestrator CLI for [`unmbt/ciallo`](https://github.com/unmbt/ciallo).

## Commands

```bash
# Run migrations embed -> schema gen -> OpenAPI snapshot test -> Eden TS/MBT SDK gen
ciallo gen [--check] [--config ciallo.config.json] [--ciallo-root ../ciallo]

# Build frontend -> optional QuickJS-NG bundle pack (native) -> moon build --release --deny-warn
ciallo build <native|js|cf> [--check] [--skip-frontend] [--config ciallo.config.json]
```

## Configuration (`ciallo.config.json`)

```json
{
  "frontendDir": "frontend",
  "gen": {
    "migrations": {
      "dir": "migrations",
      "out": "packages/repo/migrations.gen.mbt",
      "fnName": "app_migrations",
      "migrateAlias": "migrate"
    },
    "schemas": [
      { "input": "packages/contract/dto.mbt", "output": "packages/contract/dto.schema.gen.mbt" }
    ],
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
  }
}
```
