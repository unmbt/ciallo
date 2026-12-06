<script setup lang="ts">
import { createClient } from "../../lib/api.client";

const route = useRoute();
const event = import.meta.server ? useRequestEvent() : undefined;

const viewer = computed(() => {
  const q = route.query.viewer;
  if (typeof q === "string" && q.length > 0) return q;
  return "guest";
});

const { data } = await useAsyncData(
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
</script>

<template>
  <main
    data-framework="nuxt4"
    :data-viewer="data?.viewer"
    :data-runtime="data?.stats.runtime"
    :data-has-cookie="String(data?.hasCookie ?? false)"
  >
    <h1>Ciallo Nuxt 4 SSR ({{ data?.stats.total_posts ?? 0 }} posts)</h1>
    <ul>
      <li v-for="post in data?.posts ?? []" :key="post.id" :data-slug="post.slug">
        {{ post.title }}
      </li>
    </ul>
  </main>
</template>
