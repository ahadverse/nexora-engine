// Before a move to a new Chromium version: do our patches still apply to it?
//
//   node tools/port-check.mjs <chromium version> <ungoogled-chromium checkout> <new work folder>
//
// It fetches from Chromium's own repository only the files our patches touch, applies ungoogled-chromium's
// patches for those files and then ours, and looks up every header our patches include. It needs Node, git and
// patch (Git Bash has it) and no full source, compiler or Python. It does not compile: only the build PC can.
// The patches of the Windows packaging repo are not applied; check that none of them touches the same files.
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const [version, ungoogled, workArgument] = process.argv.slice(2);
if (!version || !ungoogled || !workArgument) {
  console.error('usage: node tools/port-check.mjs <chromium version> <ungoogled-chromium checkout> <new work folder>');
  process.exit(2);
}
const work = resolve(workArgument); // patch runs inside the tree, so every path to it must be absolute
if (existsSync(work)) throw new Error(`the work folder already exists: ${work}`);
const tree = join(work, 'tree');
mkdirSync(tree, { recursive: true });
const ours = join(dirname(fileURLToPath(import.meta.url)), '..', 'patches');

const series = (folder) =>
  readFileSync(join(folder, 'series'), 'utf8')
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line && !line.startsWith('#'));
const read = (folder, name) => readFileSync(join(folder, name), 'utf8').replace(/\r\n/g, '\n');

// One entry per file of a patch: { path, text }.
function split(patchText) {
  const lines = patchText.split('\n');
  const starts = [];
  for (let i = 0; i < lines.length - 1; i++) {
    if (lines[i].startsWith('--- ') && lines[i + 1].startsWith('+++ ')) starts.push(i);
  }
  const name = (line) => line.slice(4).split('\t')[0].trim().replace(/^[ab]\//, '');
  return starts.map((start, k) => {
    let end = k + 1 < starts.length ? starts[k + 1] : lines.length;
    while (end > start && /^(diff --git |index |new file mode |deleted file mode )/.test(lines[end - 1])) end--;
    const to = name(lines[start + 1]);
    const path = to === '/dev/null' ? name(lines[start]) : to;
    return { path, text: lines.slice(start, end).join('\n').replace(/\n*$/, '\n') };
  });
}

const names = series(ours);
const wanted = new Set(names.flatMap((n) => split(read(ours, n)).map((file) => file.path)));

async function gitiles(url) {
  for (let attempt = 1; ; attempt++) {
    const response = await fetch(`${url}?format=TEXT`, { headers: { 'user-agent': 'patch-check' } });
    if (response.status === 404) return null;
    if (response.ok) return Buffer.from(await response.text(), 'base64').toString('utf8');
    if (attempt === 5) throw new Error(`${response.status} ${url}`);
    await new Promise((resolve) => setTimeout(resolve, 3000 * attempt));
  }
}

const chromium = `https://chromium.googlesource.com/chromium/src/+/refs/tags/${version}`;
const deps = await gitiles(`${chromium}/DEPS`);
if (!deps) throw new Error(`Chromium has no tag ${version}`);
const v8 = `https://chromium.googlesource.com/v8/v8/+/${deps.match(/'v8_revision':\s*'([0-9a-f]{40})'/)[1]}`;
// Skia is its own repository too, at the commit DEPS names.
const skia = `https://skia.googlesource.com/skia/+/${deps.match(/'skia_revision':\s*'([0-9a-f]{40})'/)[1]}`;
const upstream = (path) => {
  if (path.startsWith('v8/')) return `${v8}/${path.slice(3)}`;
  if (path.startsWith('third_party/skia/')) return `${skia}/${path.slice('third_party/skia/'.length)}`;
  return `${chromium}/${path}`;
};

for (const path of wanted) {
  const body = await gitiles(upstream(path));
  if (body === null) continue; // made by a patch
  mkdirSync(dirname(join(tree, path)), { recursive: true });
  writeFileSync(join(tree, path), body);
}
execFileSync('git', ['init', '-q'], { cwd: tree });
execFileSync('git', ['config', 'core.autocrlf', 'false'], { cwd: tree });

function apply(text) {
  const file = join(work, 'current.patch');
  writeFileSync(file, text);
  const run = spawnSync('patch', ['-p1', '--forward', '--no-backup-if-mismatch', '-i', file], {
    cwd: tree,
    encoding: 'utf8',
  });
  if (run.error) throw run.error;
  return { ok: run.status === 0, out: run.stdout + run.stderr };
}

let problems = 0;
const theirs = join(ungoogled, 'patches');
for (const name of series(theirs)) {
  const parts = split(read(theirs, name)).filter((file) => wanted.has(file.path));
  if (!parts.length) continue;
  const { ok, out } = apply(parts.map((part) => part.text).join(''));
  if (!ok) {
    problems++;
    console.log(`FAIL ungoogled ${name}\n${out}`);
  }
}
// Kept as a commit, so a failing patch can be redone by hand on top of it (git reset --hard goes back here).
const git = (...args) =>
  execFileSync('git', ['-c', 'user.name=port-check', '-c', 'user.email=port-check@localhost', ...args], { cwd: tree });
git('add', '-A');
git('commit', '-q', '-m', 'upstream files with the ungoogled-chromium patches');
for (const name of names) {
  const { ok, out } = apply(read(ours, name));
  if (!ok) problems++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}`);
  if (!ok) console.log(out.replace(/^/gm, '      '));
}

// A header that moved or was removed is the most common reason for a patch that applies and does not compile.
const headers = new Set(
  names.flatMap((n) => [...read(ours, n).matchAll(/^\+\s*#include\s+"([^"]+)"/gm)].map((m) => m[1])),
);
const lost = [];
for (const header of headers) {
  if (existsSync(join(tree, header)) || existsSync(join(tree, 'v8', header))) continue;
  if ((await gitiles(upstream(header))) !== null) continue;
  if (header.startsWith('src/') && (await gitiles(upstream(`v8/${header}`))) !== null) continue;
  lost.push(header);
}
// Browser versions written down in our data (Edge's) must be of the same major version as the engine:
// a site compares them with the User-Agent. Four numbers make a browser version; three are a system's.
const data = join(tree, 'components/ungoogled/fingerprint_data.h');
const major = version.split('.')[0];
const stale = existsSync(data)
  ? [...readFileSync(data, 'utf8').matchAll(/"((\d+)\.\d+\.\d+\.\d+)"/g)].filter((m) => m[2] !== major).map((m) => m[1])
  : [];
if (stale.length) console.log(`FAIL fingerprint_data.h names another major version: ${stale.join(', ')}`);
problems += stale.length;

console.log(`\n${headers.size} included headers, not found: ${lost.join(', ') || 'none'}`);
console.log(`${version}: ${problems ? `${problems} patch(es) FAILED` : 'every patch applies'}`);
process.exit(problems || lost.length ? 1 : 0);
