import { Suspense } from "react";
import { headers, cookies } from "next/headers";
import { createClient } from "../lib/api.client";
import { PostComposer } from "./components/PostComposer";

export const dynamic = "force-dynamic";

async function SlowPostsFeed({ viewer, delayMs }: { viewer: string; delayMs: number }) {
  const client = createClient({
    baseUrl: "http://ciallo.internal",
  });
  const [postsResp, statsResp] = await Promise.all([
    client.listPosts(),
    client.getSiteStats(),
  ]);
  const slowResp = await fetch(`http://ciallo.internal/api/slow-posts?delay=${delayMs}`);
  const slowData = (await slowResp.json()) as {
    posts: Array<{ id: number; slug: string; title: string }>;
  };
  const hdrs = await headers();
  const cks = await cookies();
  const hasCookie = cks.has("session") || Boolean(hdrs.get("cookie"));

  return (
    <section
      data-framework="vinext-react19"
      data-viewer={viewer}
      data-runtime={statsResp.runtime}
      data-has-cookie={String(hasCookie)}
      data-slow-count={String(slowData.posts.length)}
    >
      <div
        style={{
          display: "grid",
          gridTemplateColumns: "repeat(auto-fit, minmax(170px, 1fr))",
          gap: "0.75rem",
          marginBottom: "1.25rem",
        }}
      >
        <div style={{ background: "rgba(15,23,42,0.75)", border: "1px solid rgba(148,163,184,0.16)", borderRadius: "10px", padding: "0.75rem 0.9rem" }}>
          <div style={{ fontSize: "0.74rem", textTransform: "uppercase", color: "#94a3b8" }}>Viewer</div>
          <strong>{viewer}</strong>
        </div>
        <div style={{ background: "rgba(15,23,42,0.75)", border: "1px solid rgba(148,163,184,0.16)", borderRadius: "10px", padding: "0.75rem 0.9rem" }}>
          <div style={{ fontSize: "0.74rem", textTransform: "uppercase", color: "#94a3b8" }}>Backend</div>
          <strong>{statsResp.runtime}</strong>
        </div>
        <div style={{ background: "rgba(15,23,42,0.75)", border: "1px solid rgba(148,163,184,0.16)", borderRadius: "10px", padding: "0.75rem 0.9rem" }}>
          <div style={{ fontSize: "0.74rem", textTransform: "uppercase", color: "#94a3b8" }}>next/headers Cookie</div>
          <strong>{hasCookie ? "Active (Bypass SWR)" : "Anonymous"}</strong>
        </div>
        <div style={{ background: "rgba(15,23,42,0.75)", border: "1px solid rgba(148,163,184,0.16)", borderRadius: "10px", padding: "0.75rem 0.9rem" }}>
          <div style={{ fontSize: "0.74rem", textTransform: "uppercase", color: "#94a3b8" }}>Suspense Delay</div>
          <strong>{delayMs}ms streamed</strong>
        </div>
      </div>

      <h1 style={{ margin: "0 0 0.75rem", fontSize: "1.65rem" }}>
        Ciallo + Vinext React 19 ({statsResp.total_posts} posts)
      </h1>
      <ul style={{ listStyle: "none", padding: 0, margin: 0, display: "grid", gap: "0.6rem" }}>
        {postsResp.posts.map((post) => (
          <li
            key={post.id}
            data-slug={post.slug}
            style={{
              display: "flex",
              alignItems: "center",
              gap: "0.75rem",
              background: "rgba(15,23,42,0.65)",
              border: "1px solid rgba(148,163,184,0.14)",
              borderRadius: "10px",
              padding: "0.75rem 1rem",
            }}
          >
            <span style={{ color: "#38bdf8", fontWeight: 700 }}>#{post.id}</span>
            <span style={{ flex: 1, fontWeight: 500 }}>{post.title}</span>
            <code style={{ color: "#94a3b8", fontSize: "0.82rem" }}>/{post.slug}</code>
          </li>
        ))}
      </ul>
    </section>
  );
}

export default async function HomePage({
  searchParams,
}: {
  searchParams: Promise<{ viewer?: string; delay?: string }>;
}) {
  const sp = await searchParams;
  const viewer = sp?.viewer || "guest";
  const parsedDelay = Number(sp?.delay);
  const delayMs = Number.isFinite(parsedDelay) && parsedDelay >= 0 ? Math.min(parsedDelay, 3000) : 20;

  return (
    <main
      style={{
        background: "rgba(17,25,45,0.88)",
        border: "1px solid rgba(148,163,184,0.2)",
        borderRadius: "16px",
        padding: "2rem",
        boxShadow: "0 20px 60px rgba(0,0,0,0.35)",
      }}
    >
      <header style={{ display: "flex", justifyContent: "space-between", flexWrap: "wrap", gap: "1rem", marginBottom: "1.25rem" }}>
        <div>
          <span
            style={{
              display: "inline-block",
              fontSize: "0.78rem",
              fontWeight: 600,
              color: "#38bdf8",
              background: "rgba(56,189,248,0.12)",
              border: "1px solid rgba(56,189,248,0.3)",
              borderRadius: "999px",
              padding: "0.25rem 0.7rem",
              marginBottom: "0.5rem",
            }}
          >
            Vinext 1.4 · React 19 RSC · Streaming &lt;Suspense&gt;
          </span>
          <p style={{ margin: 0, color: "#94a3b8", fontSize: "0.9rem" }}>
            Loopback via <code>http://ciallo.internal</code> · <code>next/headers</code> ALS · Single-binary QuickJS-NG or Bun
          </p>
        </div>
        <nav style={{ display: "flex", gap: "0.9rem", fontSize: "0.88rem" }}>
          <a href="/stream?delay=600" style={{ color: "#38bdf8" }}>Watch 600ms Stream ↗</a>
          <a href="/docs" target="_blank" style={{ color: "#38bdf8" }}>Scalar Docs ↗</a>
          <a href="/openapi.json" target="_blank" style={{ color: "#38bdf8" }}>OpenAPI ↗</a>
        </nav>
      </header>

      <Suspense
        fallback={
          <div
            data-suspense="fallback"
            style={{
              padding: "1.5rem",
              borderRadius: "12px",
              border: "1px dashed rgba(56,189,248,0.45)",
              color: "#bae6fd",
              marginBottom: "1rem",
            }}
          >
            Loading feed for {viewer}... (streaming React 19 &lt;Suspense&gt; shell!)
          </div>
        }
      >
        <SlowPostsFeed viewer={viewer} delayMs={delayMs} />
      </Suspense>

      <PostComposer />
    </main>
  );
}
