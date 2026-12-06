export default defineNuxtConfig({
  compatibilityDate: "2026-08-01",
  telemetry: false,
  devtools: { enabled: false },
  experimental: {
    appManifest: false,
  },
  nitro: {
    preset: "cloudflare_module",
    experimental: {
      asyncContext: true,
    },
    cloudflare: {
      deployConfig: false,
      nodeCompat: false,
    },
    minify: false,
  },
});
