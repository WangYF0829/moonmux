// Download a static ffmpeg/ffprobe build for use as an EXTERNAL TEST ORACLE only.
// It is not a runtime dependency of moonmux and is not shipped.
// Output: tools/cache/ffmpeg-win64.zip (+ .sha256 file)
//
// We resolve the release asset through the GitHub API and download the asset's
// API URL (which redirects to release-assets.githubusercontent.com) because
// direct github.com release URLs are unreliable from this network.
import { createHash } from "node:crypto";
import { createWriteStream, mkdirSync, existsSync, statSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";

const RELEASE_API = "https://api.github.com/repos/BtbN/FFmpeg-Builds/releases/tags/latest";
const ASSET_NAME = process.env.FFMPEG_ASSET || "ffmpeg-master-latest-win64-gpl-shared.zip";
const OUT_DIR = resolve(import.meta.dirname, "cache");
mkdirSync(OUT_DIR, { recursive: true });
const out = resolve(OUT_DIR, ASSET_NAME);

if (!existsSync(out) || statSync(out).size < 50_000_000) {
  const rel = await fetch(RELEASE_API, { headers: { "User-Agent": "moonmux-rewrite-oracle" } });
  if (!rel.ok) throw new Error(`release lookup failed: ${rel.status}`);
  const j = await rel.json();
  const asset = (j.assets || []).find((a) => a.name === ASSET_NAME);
  if (!asset) throw new Error(`asset not found: ${ASSET_NAME}`);
  console.log("downloading", asset.name, asset.size, asset.url);
  let lastErr;
  for (let attempt = 1; attempt <= 4 && !(existsSync(out) && statSync(out).size === asset.size); attempt++) {
    try {
      const r = await fetch(asset.url, {
        redirect: "follow",
        headers: { "User-Agent": "moonmux-rewrite-oracle", Accept: "application/octet-stream" },
      });
      if (!r.ok || !r.body) throw new Error(`download failed: ${r.status}`);
      await pipeline(Readable.fromWeb(r.body), createWriteStream(out));
      if (statSync(out).size !== asset.size) throw new Error(`size mismatch ${statSync(out).size} != ${asset.size}`);
    } catch (e) {
      lastErr = e;
      console.error(`attempt ${attempt} failed: ${e.message}`);
      await new Promise((r) => setTimeout(r, 2000));
    }
  }
  if (!(existsSync(out) && statSync(out).size === asset.size)) throw lastErr || new Error("download failed");
}
const buf = await import("node:fs").then((m) => m.readFileSync(out));
const sha = createHash("sha256").update(buf).digest("hex");
writeFileSync(out + ".sha256", `${sha}  ${ASSET_NAME}\n`);
console.log(`saved ${out} ${buf.length} bytes sha256=${sha}`);
