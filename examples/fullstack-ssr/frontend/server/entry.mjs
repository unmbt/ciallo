import { AsyncLocalStorage } from "node:async_hooks";
import { escapeHtml, renderPostList } from "./render.mjs";

const requestContext = new AsyncLocalStorage();
const INTERNAL_BASE_URL = "http://ciallo.internal";

async function fetchJson(fetcher, path) {
  const res = await fetcher(`${INTERNAL_BASE_URL}${path}`, {
    headers: { accept: "application/json" },
  });
  if (!res.ok) {
    throw new Error(`Loopback API error ${res.status} on ${path}`);
  }
  return res.json();
}

function renderStreamingSuspense(posts, viewer) {
  const encoder = new TextEncoder();
  const chunks = [
    '<!doctype html><html lang="en"><body><main>',
    `<section id="shell">Loading feed for ${escapeHtml(viewer)}...</section>`,
    '<template id="B:0">',
    `<ul>${posts.map((p) => `<li>${escapeHtml(p.title)}</li>`).join("")}</ul>`,
    "</template></main></body></html>",
  ];
  let idx = 0;
  const stream = new ReadableStream({
    pull(controller) {
      if (idx < chunks.length) {
        controller.enqueue(encoder.encode(chunks[idx++]));
      } else {
        controller.close();
      }
    },
  });
  return new Response(stream, {
    status: 200,
    headers: { "content-type": "text/html; charset=utf-8", "x-ssr-mode": "stream" },
  });
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const viewer = url.searchParams.get("viewer") || "guest";
    const fetcher = env && typeof env.fetch === "function" ? env.fetch : fetch;

    return requestContext.run({ viewer }, async () => {
      if (url.pathname === "/about") {
        return new Response(
          "<!doctype html><html><body><h1>About Ciallo WinterTC SSR</h1></body></html>",
          {
            status: 200,
            headers: { "content-type": "text/html; charset=utf-8" },
          },
        );
      }

      if (url.pathname === "/stream") {
        const postsResp = await fetchJson(fetcher, "/api/posts");
        const store = requestContext.getStore();
        return renderStreamingSuspense(postsResp.posts, store.viewer);
      }

      const [postsResp, statsResp] = await Promise.all([
        fetchJson(fetcher, "/api/posts"),
        fetchJson(fetcher, "/api/stats"),
      ]);
      const store = requestContext.getStore();
      const html = renderPostList(postsResp.posts, statsResp, store.viewer);
      return new Response(html, {
        status: 200,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "x-ssr-viewer": store.viewer,
        },
      });
    });
  },
};
