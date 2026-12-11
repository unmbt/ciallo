# `@unmbt/vite-plugin-ciallo`

Vite plugins for bundling WinterTC-compatible React / Vinext SSR applications targeting **`unmbt/ciallo`** across QuickJS-NG (single native binary), Bun, Node.js, and Cloudflare Workers.

## Usage

```ts
import { defineConfig } from "vite";
import vinext from "vinext";
import { cialloVinext } from "@unmbt/vite-plugin-ciallo";

export default defineConfig({
  plugins: cialloVinext({
    vinext: vinext(),
    apiProxyTarget: "http://127.0.0.1:8080",
  }),
});
```

Or compose the individual plugins directly:

```ts
import { defineConfig } from "vite";
import vinext from "vinext";
import { cialloWintertcShims, cialloBundleSsrReact } from "@unmbt/vite-plugin-ciallo";

export default defineConfig({
  plugins: [cialloWintertcShims(), vinext(), cialloBundleSsrReact()],
});
```
