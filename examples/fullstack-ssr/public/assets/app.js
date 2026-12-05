// Browser hydration bootstrap for Ciallo WinterTC SSR example.
// Uses the generated Eden TypeScript SDK (`frontend/api.client.ts`) with
// `baseUrl: window.location.origin` on the browser and `http://ciallo.internal` during SSR.
export function resolveApiBaseUrl(isSsr) {
  return isSsr ? "http://ciallo.internal" : window.location.origin;
}
export function hydrateSuspenseTemplates() {
  const tpl = document.getElementById("B:0");
  const shell = document.getElementById("shell");
  if (tpl && shell) {
    shell.replaceWith(tpl.content.cloneNode(true));
  }
}
if (typeof document !== "undefined") {
  hydrateSuspenseTemplates();
}
