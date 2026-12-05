// Rabbita browser hydration entry stub for Ciallo fullstack-rabbita example.
// Reads HTML-safe JSON payload from `<script id="__ciallo_rabbita_state__">`.
export function readHydrationState() {
  const el = document.getElementById("__ciallo_rabbita_state__");
  if (!el || !el.textContent) return null;
  return JSON.parse(el.textContent);
}
export function hydrateApp() {
  const state = readHydrationState();
  const root = document.getElementById("app");
  if (root && state) {
    root.dataset.hydrated = "true";
  }
  return state;
}
if (typeof document !== "undefined") {
  hydrateApp();
}
