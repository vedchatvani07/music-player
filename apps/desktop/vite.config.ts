import { defineConfig, type Plugin } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import JavaScriptObfuscator from "javascript-obfuscator";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const host = process.env.TAURI_DEV_HOST;

function meloReleaseHardening(): Plugin {
  return {
    name: "melo-release-hardening",
    apply: "build",
    enforce: "post",
    generateBundle(_options, bundle) {
      for (const [fileName, asset] of Object.entries(bundle)) {
        if (asset.type !== "chunk" || !fileName.endsWith(".js")) continue;
        // Skip tiny runtime shims or worker helpers where wrapping adds nothing
        if (asset.code.length < 256) continue;
        const obfuscated = JavaScriptObfuscator.obfuscate(asset.code, {
          compact: true,
          controlFlowFlattening: false,
          deadCodeInjection: false,
          debugProtection: false,
          selfDefending: false,
          renameGlobals: false,
          ignoreImports: true,
          identifierNamesGenerator: "hexadecimal",
          stringArray: true,
          stringArrayEncoding: ["base64"],
          stringArrayThreshold: 0.75,
          splitStrings: false,
          transformObjectKeys: false,
          sourceMap: false,
        });
        asset.code = obfuscated.getObfuscatedCode();
      }
    },
  };
}

// https://vite.dev/config/
export default defineConfig({
  plugins: [tailwindcss(), react(), meloReleaseHardening()],
  define: {
    "process.env": {},
  },
  build: {
    sourcemap: false,
  },
  resolve: {
    alias: {
      "@melo/ui": path.resolve(__dirname, "../../packages/ui/src/index.ts"),
    },
  },

  // Vite options tailored for Tauri development and only applied in `tauri dev` or `tauri build`
  //
  // 1. prevent Vite from obscuring rust errors
  clearScreen: false,
  // 2. tauri expects a fixed port, fail if that port is not available
  server: {
    port: 1420,
    strictPort: true,
    host: host || false,
    hmr: host
      ? {
          protocol: "ws",
          host,
          port: 1421,
        }
      : undefined,
    proxy: {
      '/api': {
        target: 'http://localhost:3001',
        changeOrigin: true,
      },
      '/music': {
        target: 'http://localhost:3001',
        changeOrigin: true,
      },
    },
    watch: {
      // 3. tell Vite to ignore watching `src-tauri`
      ignored: ["**/src-tauri/**"],
    },
  },
});
