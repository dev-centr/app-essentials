#!/usr/bin/env node
import { createHash } from 'node:crypto';
import { mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join, basename } from 'node:path';

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (!arg.startsWith('--')) continue;
    const key = arg.slice(2);
    const next = argv[i + 1];
    if (next && !next.startsWith('--')) {
      out[key] = next;
      i++;
    } else {
      out[key] = 'true';
    }
  }
  return out;
}

function detectArtifactMeta(fileName) {
  const lower = fileName.toLowerCase();
  let os = 'linux';
  if (/windows|win32|win64|-win-|\.msi$|\.exe$/.test(lower)) os = 'windows';
  else if (/macos|darwin|osx|\.dmg$|\.pkg$/.test(lower)) os = 'macos';
  else if (/linux|\.appimage$|\.deb$|\.tar\.gz$|\.tgz$/.test(lower)) os = 'linux';

  let arch = 'x64';
  if (/arm64|aarch64/.test(lower)) arch = 'arm64';
  else if (/universal/.test(lower)) arch = 'universal';
  else if (/(x86|i686|win32)/.test(lower) && !/(x64|x86_64|amd64)/.test(lower)) arch = 'x86';

  let kind = 'binary';
  if (lower.endsWith('.msi')) kind = 'msi';
  else if (/(setup|installer|-nsis).*\.exe$/.test(lower)) kind = 'nsis';
  else if (lower.endsWith('.exe')) kind = 'portable';
  else if (lower.endsWith('.dmg')) kind = 'dmg';
  else if (lower.endsWith('.pkg')) kind = 'pkg';
  else if (lower.endsWith('.appimage')) kind = 'appimage';
  else if (lower.endsWith('.deb')) kind = 'deb';
  else if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) kind = 'tar.gz';
  else if (lower.endsWith('.zip')) kind = 'zip';

  return { os, arch, kind };
}

function walkFiles(dir) {
  const results = [];
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    const st = statSync(full);
    if (st.isDirectory()) {
      results.push(...walkFiles(full));
    } else if (
      st.isFile() &&
      !['latest.json', 'SHA256SUMS', 'SHA256SUMS.txt'].includes(entry) &&
      !/\.(sig|sha256|blockmap)$/i.test(entry)
    ) {
      results.push({ full, name: basename(full), size: st.size });
    }
  }
  return results.sort((a, b) => a.name.localeCompare(b.name));
}

const args = parseArgs(process.argv.slice(2));
for (const req of ['app', 'version', 'repo', 'tag', 'dir', 'out']) {
  if (!args[req]) {
    console.error(`Missing --${req}`);
    process.exit(2);
  }
}

const cleanVersion = args.version.replace(/^v/, '');
const channel = args.channel || 'stable';
const buildId = args['build-id'] || cleanVersion;
const releaseNotesUrl =
  args['notes-url'] || `https://github.com/${args.repo}/releases/tag/${args.tag}`;

mkdirSync(args.out, { recursive: true });
const files = walkFiles(args.dir);
const artifacts = [];
const sumLines = [];

for (const file of files) {
  const sha256 = createHash('sha256').update(readFileSync(file.full)).digest('hex');
  sumLines.push(`${sha256}  ${file.name}`);
  const meta = detectArtifactMeta(file.name);
  artifacts.push({
    os: meta.os,
    arch: meta.arch,
    kind: meta.kind,
    name: file.name,
    url: `https://github.com/${args.repo}/releases/download/${args.tag}/${encodeURIComponent(file.name)}`,
    sha256,
    size: file.size,
  });
}

const feed = {
  schema: 'devcentr.update-feed/v1',
  app: args.app,
  channel,
  version: cleanVersion,
  buildId,
  publishedAt: new Date().toISOString().replace(/\.\d{3}Z$/, 'Z'),
  releaseNotesUrl,
  ...(args.notes ? { notes: args.notes } : {}),
  artifacts,
};

writeFileSync(join(args.out, 'latest.json'), JSON.stringify(feed, null, 2) + '\n', 'utf8');
writeFileSync(join(args.out, 'SHA256SUMS.txt'), sumLines.join('\n') + (sumLines.length ? '\n' : ''), 'utf8');
console.log(`Emitted latest.json (${artifacts.length} artifacts) and SHA256SUMS.txt to ${args.out}`);
