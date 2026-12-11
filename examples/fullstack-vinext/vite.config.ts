import { defineConfig } from "vite";
import vinext from "vinext";
import { cialloVinext } from "@unmbt/vite-plugin-ciallo";

export default defineConfig({
  plugins: cialloVinext({
    vinext: vinext(),
  }),
});
