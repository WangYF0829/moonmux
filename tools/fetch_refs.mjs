// Download pinned source snapshots of the reference implementations.
// Run: node tools/fetch_refs.mjs
// Output: reference/<name>-<sha>.tar.gz, reference/SOURCES.json
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync, existsSync, statSync } from "node:fs";
import { resolve } from "node:path";

const ROOT = resolve(import.meta.dirname, "..");
const REF = resolve(ROOT, "reference");
mkdirSync(REF, { recursive: true });

const REFS = [
  { name: "ogg", repo: "RustAudio/ogg", branch: "master", url: "https://github.com/RustAudio/ogg" },
  { name: "hound", repo: "ruuda/hound", branch: "release", url: "https://github.com/ruuda/hound" },
];

const headers = { "User-Agent": "moonmux-rewrite-refs" };

async function getCommit(repo, branch) {
  const r = await fetch(`https://api.github.com/repos/${repo}/commits/${branch}`, { headers });
  if (!r.ok) throw new Error(`commit lookup failed ${repo}@${branch}: ${r.status}`);
  const j = await r.json();
  return { sha: j.sha, date: j.commit.author.date, message: j.commit.message.split("\n")[0] };
}

const sources = [];
for (const ref of REFS) {
  const commit = await getCommit(ref.repo, ref.branch);
  const tarball = `https://codeload.github.com/${ref.repo}/tar.gz/${commit.sha}`;
  const out = resolve(REF, `${ref.name}-${commit.sha.slice(0, 12)}.tar.gz`);
  if (!existsSync(out) || statSync(out).size === 0) {
    const r = await fetch(tarball, { headers });
    if (!r.ok) throw new Error(`download failed ${ref.repo}: ${r.status}`);
    const buf = Buffer.from(await r.arrayBuffer());
    writeFileSync(out, buf);
  }
  const buf = await import("node:fs").then((m) => m.readFileSync(out));
  const sha256 = createHash("sha256").update(buf).digest("hex");
  console.log(`${ref.name}: ${commit.sha} ${commit.date} ${out} ${buf.length} bytes sha256=${sha256}`);
  sources.push({
    name: ref.name,
    repo: ref.repo,
    branch: ref.branch,
    url: ref.url,
    commit: commit.sha,
    commit_date: commit.date,
    commit_subject: commit.message,
    tarball_url: tarball,
    tarball: `reference/${ref.name}-${commit.sha.slice(0, 12)}.tar.gz`,
    tarball_bytes: buf.length,
    tarball_sha256: sha256,
    fetched_at: new Date().toISOString(),
  });
}
writeFileSync(resolve(REF, "SOURCES.json"), JSON.stringify(sources, null, 2) + "\n");
console.log("wrote reference/SOURCES.json");
