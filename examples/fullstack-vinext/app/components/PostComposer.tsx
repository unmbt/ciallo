"use client";

import { useEffect, useState } from "react";

export function PostComposer() {
  const [title, setTitle] = useState("");
  const [status, setStatus] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [hydrated, setHydrated] = useState(false);

  useEffect(() => {
    setHydrated(true);
  }, []);

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    const clean = title.trim();
    if (!clean || submitting) return;
    setSubmitting(true);
    setStatus("");
    try {
      const resp = await fetch("/api/posts", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ title: clean }),
      });
      if (!resp.ok) {
        const err = await resp.json().catch(() => ({ detail: `HTTP ${resp.status}` }));
        setStatus(`Error: ${err.detail || resp.status}`);
        return;
      }
      setTitle("");
      setStatus("Saved! Reloading to stream the updated React 19 RSC tree...");
      window.location.reload();
    } finally {
      setSubmitting(false);
    }
  }

  async function toggleSession(enable: boolean) {
    await fetch("/api/session", { method: enable ? "POST" : "DELETE" });
    window.location.reload();
  }

  return (
    <section style={{ marginTop: "1.5rem", marginBottom: "1.5rem" }}>
      <div style={{ fontSize: "0.82rem", color: "#94a3b8", marginBottom: "0.6rem" }}>
        React 19 Client Component: <strong>{hydrated ? "Hydrated (Interactive)" : "Server HTML"}</strong>
      </div>
      <form onSubmit={onSubmit} style={{ display: "flex", gap: "0.6rem", marginBottom: "0.75rem" }}>
        <input
          type="text"
          value={title}
          onChange={(e) => setTitle(e.target.value)}
          placeholder="Add a note via POST /api/posts..."
          style={{
            flex: 1,
            background: "#0b1224",
            border: "1px solid rgba(148,163,184,0.28)",
            borderRadius: "8px",
            color: "#e6edf8",
            padding: "0.65rem 0.85rem",
            fontSize: "0.95rem",
          }}
        />
        <button
          type="submit"
          disabled={submitting}
          style={{
            background: "#38bdf8",
            color: "#082f49",
            border: "none",
            borderRadius: "8px",
            padding: "0.6rem 1rem",
            fontWeight: 600,
            cursor: "pointer",
          }}
        >
          {submitting ? "Saving..." : "Add Note"}
        </button>
      </form>
      <div style={{ display: "flex", gap: "0.6rem", flexWrap: "wrap" }}>
        <button
          type="button"
          onClick={() => toggleSession(true)}
          style={{
            background: "rgba(51,65,85,0.7)",
            color: "#e6edf8",
            border: "1px solid rgba(148,163,184,0.25)",
            borderRadius: "8px",
            padding: "0.55rem 0.9rem",
            cursor: "pointer",
            fontWeight: 600,
          }}
        >
          Set Session Cookie
        </button>
        <button
          type="button"
          onClick={() => toggleSession(false)}
          style={{
            background: "rgba(51,65,85,0.7)",
            color: "#e6edf8",
            border: "1px solid rgba(148,163,184,0.25)",
            borderRadius: "8px",
            padding: "0.55rem 0.9rem",
            cursor: "pointer",
            fontWeight: 600,
          }}
        >
          Clear Cookie
        </button>
      </div>
      {status ? <p style={{ color: "#38bdf8", fontSize: "0.9rem", marginTop: "0.6rem" }}>{status}</p> : null}
    </section>
  );
}
