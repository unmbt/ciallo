<script setup lang="ts">
import { createClient } from "../../lib/api.client";

const route = useRoute();
const event = import.meta.server ? useRequestEvent() : undefined;

const viewer = computed(() => {
  const q = route.query.viewer;
  if (typeof q === "string" && q.length > 0) return q;
  return "guest";
});

const { data, refresh } = await useAsyncData(
  () => `ciallo-home-${viewer.value}`,
  async () => {
    const cfEnv = (event?.context as { cloudflare?: { env?: { fetch?: typeof fetch } } } | undefined)
      ?.cloudflare?.env;
    const fetcher =
      import.meta.server && cfEnv && typeof cfEnv.fetch === "function"
        ? cfEnv.fetch
        : globalThis.fetch;

    const client = createClient({
      baseUrl: import.meta.server ? "http://ciallo.internal" : "",
      fetch: fetcher,
    });

    const [postsResp, statsResp] = await Promise.all([
      client.listPosts(),
      client.getSiteStats(),
    ]);

    const cookieHeader = import.meta.server ? event?.headers.get("cookie") ?? "" : "";
    return {
      posts: postsResp.posts,
      stats: statsResp,
      viewer: viewer.value,
      hasCookie: cookieHeader.length > 0,
    };
  },
);

const newTitle = ref("");
const submitting = ref(false);
const statusMessage = ref("");
const hydrated = ref(false);
onMounted(() => {
  hydrated.value = true;
});

async function addPost() {
  const title = newTitle.value.trim();
  if (!title || submitting.value) return;
  submitting.value = true;
  statusMessage.value = "";
  try {
    const resp = await fetch("/api/posts", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ title }),
    });
    if (!resp.ok) {
      const err = await resp.json().catch(() => ({ detail: `HTTP ${resp.status}` }));
      statusMessage.value = `Error: ${err.detail || resp.status}`;
      return;
    }
    newTitle.value = "";
    statusMessage.value = "Created! Reload the page (or enable Session Cookie to bypass SWR).";
    await refresh();
  } finally {
    submitting.value = false;
  }
}

async function toggleSession(enable: boolean) {
  await fetch("/api/session", { method: enable ? "POST" : "DELETE" });
  statusMessage.value = enable
    ? "Session Cookie set — reloads now bypass shared SWR cache (anti-cache-poisoning)."
    : "Session Cookie cleared — reloads return to shared SWR caching.";
  if (typeof window !== "undefined") {
    window.location.reload();
  }
}
</script>

<template>
  <main
    class="card"
    data-framework="nuxt4"
    :data-viewer="data?.viewer"
    :data-runtime="data?.stats.runtime"
    :data-has-cookie="String(data?.hasCookie ?? false)"
  >
    <header class="header">
      <div>
        <span class="badge">Nuxt 4.7 · Vue 3.5 · Nitro cloudflare_module</span>
        <h1>Ciallo + Nuxt 4 Fullstack ({{ data?.stats.total_posts ?? 0 }} posts)</h1>
        <p class="subtitle">
          SSR loopback via <code>http://ciallo.internal</code> · Nitro <code>unctx</code>
          AsyncLocalStorage · Single-binary QuickJS-NG <code>.rodata</code> or Bun
          <code>JsNativeModuleEngine</code>
        </p>
      </div>
      <nav class="nav">
        <a href="/docs" target="_blank">Scalar API Docs ↗</a>
        <a href="/openapi.json" target="_blank">OpenAPI 3.1 ↗</a>
      </nav>
    </header>

    <section class="meta-grid">
      <div class="pill">
        <span class="label">Viewer</span>
        <strong>{{ data?.viewer }}</strong>
      </div>
      <div class="pill">
        <span class="label">Backend</span>
        <strong>{{ data?.stats.runtime }}</strong>
      </div>
      <div class="pill">
        <span class="label">Session Cookie (SWR Bypass)</span>
        <strong>{{ data?.hasCookie ? "Active (Bypass SWR)" : "Anonymous (SWR Cached)" }}</strong>
      </div>
      <div class="pill">
        <span class="label">Vue Hydration</span>
        <strong>{{ hydrated ? "Hydrated (Client Active)" : "Server HTML" }}</strong>
      </div>
    </section>

    <section class="actions">
      <form class="composer" @submit.prevent="addPost">
        <input
          v-model="newTitle"
          type="text"
          placeholder="Add a note via POST /api/posts..."
          class="input"
        />
        <button type="submit" class="btn primary" :disabled="submitting">
          {{ submitting ? "Saving..." : "Add Note" }}
        </button>
      </form>
      <div class="session-controls">
        <button type="button" class="btn" @click="toggleSession(true)">
          Set Session Cookie
        </button>
        <button type="button" class="btn" @click="toggleSession(false)">
          Clear Cookie
        </button>
      </div>
      <p v-if="statusMessage" class="status">{{ statusMessage }}</p>
    </section>

    <section>
      <h2>Posts from Ciallo API</h2>
      <ul class="list">
        <li v-for="post in data?.posts ?? []" :key="post.id" :data-slug="post.slug" class="item">
          <span class="item-id">#{{ post.id }}</span>
          <span class="item-title">{{ post.title }}</span>
          <code class="item-slug">/{{ post.slug }}</code>
        </li>
      </ul>
    </section>
  </main>
</template>

<style scoped>
.card {
  background: rgba(17, 25, 45, 0.88);
  border: 1px solid rgba(148, 163, 184, 0.2);
  border-radius: 16px;
  padding: 2rem;
  box-shadow: 0 20px 60px rgba(0, 0, 0, 0.35);
}
.header {
  display: flex;
  justify-content: space-between;
  gap: 1rem;
  flex-wrap: wrap;
  margin-bottom: 1.5rem;
}
.badge {
  display: inline-block;
  font-size: 0.78rem;
  font-weight: 600;
  color: #34d399;
  background: rgba(52, 211, 153, 0.12);
  border: 1px solid rgba(52, 211, 153, 0.3);
  border-radius: 999px;
  padding: 0.25rem 0.7rem;
  margin-bottom: 0.6rem;
}
h1 {
  margin: 0 0 0.4rem;
  font-size: 1.7rem;
}
.subtitle {
  margin: 0;
  color: #94a3b8;
  font-size: 0.92rem;
  line-height: 1.5;
}
.nav {
  display: flex;
  gap: 1rem;
  align-items: flex-start;
  font-size: 0.9rem;
}
.meta-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(170px, 1fr));
  gap: 0.75rem;
  margin-bottom: 1.5rem;
}
.pill {
  background: rgba(15, 23, 42, 0.75);
  border: 1px solid rgba(148, 163, 184, 0.16);
  border-radius: 10px;
  padding: 0.75rem 0.9rem;
  display: flex;
  flex-direction: column;
  gap: 0.25rem;
}
.label {
  font-size: 0.74rem;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  color: #94a3b8;
}
.actions {
  margin-bottom: 1.5rem;
}
.composer {
  display: flex;
  gap: 0.6rem;
  margin-bottom: 0.75rem;
}
.input {
  flex: 1;
  background: #0b1224;
  border: 1px solid rgba(148, 163, 184, 0.28);
  border-radius: 8px;
  color: #e6edf8;
  padding: 0.65rem 0.85rem;
  font-size: 0.95rem;
}
.btn {
  background: rgba(51, 65, 85, 0.7);
  color: #e6edf8;
  border: 1px solid rgba(148, 163, 184, 0.25);
  border-radius: 8px;
  padding: 0.6rem 1rem;
  cursor: pointer;
  font-weight: 600;
}
.btn.primary {
  background: #10b981;
  color: #052e16;
  border-color: transparent;
}
.session-controls {
  display: flex;
  gap: 0.6rem;
}
.status {
  margin: 0.75rem 0 0;
  color: #34d399;
  font-size: 0.9rem;
}
h2 {
  font-size: 1.1rem;
  margin: 0 0 0.75rem;
}
.list {
  list-style: none;
  padding: 0;
  margin: 0;
  display: grid;
  gap: 0.6rem;
}
.item {
  display: flex;
  align-items: center;
  gap: 0.75rem;
  background: rgba(15, 23, 42, 0.65);
  border: 1px solid rgba(148, 163, 184, 0.14);
  border-radius: 10px;
  padding: 0.75rem 1rem;
}
.item-id {
  color: #60a5fa;
  font-weight: 700;
}
.item-title {
  flex: 1;
  font-weight: 500;
}
.item-slug {
  color: #94a3b8;
  font-size: 0.82rem;
}
</style>
