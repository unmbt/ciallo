import test from "node:test";
import assert from "node:assert/strict";
import { CookieClient } from "../dist/index.js";

test("CookieClient manages Set-Cookie lifecycle, automatic CSRF fetch, and same-origin headers", async () => {
  let csrfFetches = 0;
  const seenMutations = [];

  const mockFetch = async (input, init) => {
    const req = new Request(input, init);
    const url = new URL(req.url);

    if (req.method === "GET" && url.pathname === "/api/csrf") {
      csrfFetches += 1;
      const headers = new Headers({ "content-type": "application/json" });
      headers.append("set-cookie", "__Host-csrf=tok-123; Path=/; SameSite=Lax");
      headers.append("set-cookie", "sid=sess-abc; Path=/; HttpOnly");
      return new Response(JSON.stringify({ csrf: "tok-123" }), { status: 200, headers });
    }

    if (req.method === "POST" && url.pathname === "/api/items") {
      const body = await req.json();
      seenMutations.push({
        cookie: req.headers.get("cookie"),
        csrfHeader: req.headers.get("x-csrf-token"),
        secFetchSite: req.headers.get("sec-fetch-site"),
        origin: req.headers.get("origin"),
        body,
      });
      if (req.headers.get("x-csrf-token") !== "tok-123") {
        return new Response("Forbidden", { status: 403 });
      }
      return new Response(JSON.stringify({ ok: true, item: body.title }), {
        status: 201,
        headers: { "content-type": "application/json" },
      });
    }

    if (req.method === "POST" && url.pathname === "/api/logout") {
      const headers = new Headers({ "content-type": "application/json" });
      headers.append("set-cookie", "sid=; Path=/; Max-Age=0");
      return new Response(JSON.stringify({ ok: true }), { status: 200, headers });
    }

    if (req.method === "GET" && url.pathname === "/api/me") {
      return new Response(JSON.stringify({ cookie: req.headers.get("cookie") }), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    }

    return new Response("Not Found", { status: 404 });
  };

  const client = new CookieClient({
    baseUrl: "http://127.0.0.1:8080",
    fetch: mockFetch,
    csrfEndpoint: "/api/csrf",
  });

  // Safe GET does not trigger CSRF bootstrap
  const meBefore = await client.requestJson("/api/me");
  assert.equal(csrfFetches, 0);
  assert.equal(meBefore.data.cookie, null);

  // Unsafe POST automatically fetches CSRF cookie and attaches headers
  const created = await client.post("/api/items", { title: "task-1" });
  assert.equal(created.status, 201);
  assert.equal(csrfFetches, 1);
  assert.equal(seenMutations.length, 1);
  assert.equal(seenMutations[0].csrfHeader, "tok-123");
  assert.equal(seenMutations[0].secFetchSite, "same-origin");
  assert.equal(seenMutations[0].origin, "http://127.0.0.1:8080");
  assert.match(seenMutations[0].cookie ?? "", /__Host-csrf=tok-123/);
  assert.match(seenMutations[0].cookie ?? "", /sid=sess-abc/);

  // Second POST reuses cached CSRF cookie without re-calling /api/csrf
  const created2 = await client.post("/api/items", { title: "task-2" });
  assert.equal(created2.status, 201);
  assert.equal(csrfFetches, 1);

  // Max-Age=0 removes session cookie from jar
  await client.post("/api/logout");
  assert.equal(client.getCookie("sid"), undefined);
  assert.equal(client.getCookie("__Host-csrf"), "tok-123");
});

test("CookieClient handles FormData content-type stripping, Max-Age > Expires, path-scoped CSRF, and IPv6 Secure cookies", async () => {
  let seenFormContentType = null;
  let seenPathCsrf = null;
  let seenIpv6Cookie = null;

  const mockFetch = async (input, init) => {
    const req = new Request(input, init);
    const url = new URL(req.url);
    if (url.pathname === "/seed") {
      const headers = new Headers();
      headers.append("set-cookie", "csrf_token=root-tok; Path=/");
      headers.append("set-cookie", "csrf_token=v1-tok; Path=/api/v1");
      headers.append(
        "set-cookie",
        "keep=yes; Path=/; Max-Age=3600; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
      );
      headers.append("set-cookie", "__Host-csrf=sec-tok; Path=/; Secure");
      return new Response("ok", { status: 200, headers });
    }
    if (url.pathname === "/api/v1/upload") {
      seenFormContentType = req.headers.get("content-type");
      seenPathCsrf = req.headers.get("x-csrf-token");
      seenIpv6Cookie = req.headers.get("cookie");
      return new Response("ok", { status: 200 });
    }
    return new Response("not found", { status: 404 });
  };

  const client = new CookieClient({
    baseUrl: "http://[::1]:8080",
    fetch: mockFetch,
    headers: { "content-type": "application/json" },
    csrfCookieNames: ["csrf_token"],
  });

  await client.get("/seed");
  // RFC 6265 §5.3: Max-Age takes precedence over past Expires
  assert.equal(client.getCookie("keep"), "yes");

  const fd = new FormData();
  fd.append("file", new Blob(["abc"], { type: "text/plain" }), "a.txt");
  await client.post("/api/v1/upload", fd);

  // FormData must NOT carry default application/json content-type
  assert.ok(!seenFormContentType || seenFormContentType.startsWith("multipart/form-data"));
  // Path-scoped CSRF must select /api/v1 token over / token
  assert.equal(seenPathCsrf, "v1-tok");
  // IPv6 loopback must transmit Secure cookies
  assert.match(seenIpv6Cookie ?? "", /__Host-csrf=sec-tok/);
});
