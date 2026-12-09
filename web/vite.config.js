import { defineConfig, loadEnv } from "vite";
import accountProxy from "./api/account/[action].js";

export default defineConfig(({ mode }) => {
  process.env.FIELDNOTE_WORKER_ORIGIN ??= loadEnv(mode, process.cwd(), "FIELDNOTE_").FIELDNOTE_WORKER_ORIGIN || "";
  const middleware = (request, response, next) => {
    if (request.url?.startsWith("/api/account/")) {
      void accountProxy(request, response);
      return;
    }
    next();
  };
  return {
    plugins: [{
      name: "local-account-proxy",
      configureServer(server) {
        server.middlewares.use(middleware);
      },
      configurePreviewServer(server) {
        server.middlewares.use(middleware);
      },
    }],
  };
});
