import ssrEntry from "../../frontend/server/entry.mjs";
import { create_fetch } from "../../../../_build/js/release/build/unmbt/ciallo-example-fullstack-ssr/cmd/worker-js/worker-js.js";

const fetch = create_fetch(ssrEntry);
export default { fetch };
