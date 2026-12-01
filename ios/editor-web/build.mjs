import { build } from "esbuild";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const outPath = resolve(here, "../XenonApp/Editor/dist/editor.html");

const [jsResult, cssResult] = await Promise.all([
  build({
    entryPoints: [resolve(here, "src/editor.ts")],
    bundle: true,
    minify: true,
    format: "iife",
    target: ["safari17"],
    write: false,
  }),
  build({
    stdin: {
      contents: readFileSync(resolve(here, "src/editor.css"), "utf8"),
      loader: "css",
    },
    minify: true,
    write: false,
  }),
]);

const js = jsResult.outputFiles[0].text.replace(/<\/script/gi, "<\\/script");
const css = cssResult.outputFiles[0].text;

const html = `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
<style>${css}</style>
</head>
<body>
<div id="editor"></div>
<script>${js}</script>
</body>
</html>
`;

mkdirSync(dirname(outPath), { recursive: true });
writeFileSync(outPath, html, "utf8");
console.log(`Built ${outPath} (${(Buffer.byteLength(html) / 1024).toFixed(1)} KB)`);
