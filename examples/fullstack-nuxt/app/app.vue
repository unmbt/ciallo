<template>
  <div id="ciallo-nuxt-root" class="shell">
    <NuxtPage />
  </div>
</template>

<style>
:root {
  color-scheme: dark;
  font-family: ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
}
body {
  margin: 0;
  background: radial-gradient(circle at top, #15213b 0%, #0b1020 55%, #070b14 100%);
  color: #e6edf8;
  min-height: 100vh;
}
.shell {
  max-width: 820px;
  margin: 0 auto;
  padding: 2.5rem 1.25rem 4rem;
}
a {
  color: #60a5fa;
  text-decoration: none;
}
a:hover {
  text-decoration: underline;
}
</style>
