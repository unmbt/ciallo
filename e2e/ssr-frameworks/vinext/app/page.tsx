import { Suspense } from "react";
import { headers, cookies } from "next/headers";
import { createClient } from "../lib/api.client";

export const dynamic = "force-dynamic";

async function SlowPostsFeed({ viewer }: { viewer: string }) {
  const client = createClient({
    baseUrl: "http://ciallo.internal",
  });
  const [postsResp, statsResp] = await Promise.all([
    client.listPosts(),
    client.getSiteStats(),
  ]);
  // Also fetch the delayed endpoint so Suspense genuinely streams multiple chunks
  const slowResp = await fetch("http://ciallo.internal/api/slow-posts?delay=20");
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
      <h1>Ciallo Vinext React 19 SSR ({statsResp.total_posts} posts)</h1>
      <ul>
        {postsResp.posts.map((post) => (
          <li key={post.id} data-slug={post.slug}>
            {post.title}
          </li>
        ))}
      </ul>
    </section>
  );
}

export default async function HomePage({
  searchParams,
}: {
  searchParams: Promise<{ viewer?: string }>;
}) {
  const sp = await searchParams;
  const viewer = sp?.viewer || "guest";

  return (
    <main>
      <Suspense fallback={<div data-suspense="fallback">Loading feed for {viewer}...</div>}>
        <SlowPostsFeed viewer={viewer} />
      </Suspense>
    </main>
  );
}
