export function escapeHtml(str) {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

export function renderPostList(posts, stats, viewer) {
  const items = posts
    .map((p) => `<li data-slug="${escapeHtml(p.slug)}">${escapeHtml(p.title)}</li>`)
    .join("");
  return [
    "<!doctype html>",
    '<html lang="en"><head><meta charset="utf-8"><title>Ciallo WinterTC SSR</title>',
    '<link rel="stylesheet" href="/assets/app.css">',
    '<script type="module" src="/assets/app.js"></script></head><body>',
    `<main data-viewer="${escapeHtml(viewer)}" data-runtime="${escapeHtml(stats.runtime)}">`,
    `<h1>Ciallo WinterTC SSR (${stats.total_posts} posts)</h1>`,
    `<ul>${items}</ul>`,
    "</main></body></html>",
  ].join("");
}
