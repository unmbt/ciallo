export default defineEventHandler(async () => {
  // Yield across a microtask boundary, then recover the request event strictly
  // from Nitro's unctx AsyncLocalStorage (`useEvent()`).
  await Promise.resolve();
  const ev = useEvent();
  const url = getRequestURL(ev);
  const viewer = url.searchParams.get("viewer") || "guest";
  setResponseHeader(ev, "x-nuxt-als-viewer", viewer);
});
