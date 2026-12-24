import test, { before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

// Le vrai serveur, dans le simulateur local de Cloudflare.
const port = 8700 + Math.floor(Math.random() * 200);
const base = `http://127.0.0.1:${port}`;
const data = mkdtempSync(join(tmpdir(), "volti-"));
let server;

before(async () => {
  server = spawn("npx", ["wrangler", "dev", "--port", String(port), "--persist-to", data, "--show-interactive-dev-session=false"], {
    cwd: fileURLToPath(new URL("..", import.meta.url)),
    env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1" },
    detached: true,
  });
  let log = "";
  server.stdout.on("data", (d) => (log += d));
  server.stderr.on("data", (d) => (log += d));
  for (let i = 0; i < 120; i++) {
    try { if ((await fetch(base + "/v1/status")).ok) return; } catch {}
    await new Promise((r) => setTimeout(r, 250));
  }
  throw new Error("Le serveur local ne démarre pas :\n" + log);
});
after(() => {
  try { process.kill(-server.pid); } catch {}
  rmSync(data, { recursive: true, force: true });
});

const call = async (method, path, { key, body, raw } = {}) => {
  const r = await fetch(new URL(path, base), {
    method,
    headers: { ...(key ? { authorization: `Bearer ${key}` } : {}) },
    body: raw ?? (body === undefined ? undefined : JSON.stringify(body)),
  });
  return { status: r.status, data: await r.json().catch(() => null) };
};
const score = (title) => ({ id: `score/${randomUUID()}`, body: JSON.stringify({ title }) });

let owner;

test("le premier appareil devient propriétaire, pas le deuxième", async () => {
  assert.deepEqual((await call("GET", "/v1/status")).data, { app: "volti", claimed: false });
  const tries = await Promise.all([1, 2, 3].map(() => call("POST", "/v1/library", { body: { name: "Moi" } })));
  const ok = tries.filter((t) => t.status === 200);
  assert.equal(ok.length, 1);
  owner = ok[0].data.key;
  assert.equal((await call("POST", "/v1/library", { body: { name: "Intrus" } })).status, 403);
});

test("sans clé ou avec une mauvaise clé, rien ne passe", async () => {
  assert.equal((await call("GET", "/v1/changes?since=0")).status, 401);
  assert.equal((await call("GET", "/v1/changes?since=0", { key: "x".repeat(40) })).status, 401);
});

test("envoi, réception, conflit, suppression", async () => {
  const s = score("Prélude");
  const first = await call("POST", "/v1/changes", { key: owner, body: { changes: [{ ...s, base: 0 }] } });
  assert.equal(first.data.accepted.length, 1);
  const seq = first.data.accepted[0].seq;

  const page = await call("GET", "/v1/changes?since=0", { key: owner });
  assert.equal(page.data.changes.at(-1).body, s.body);
  assert.equal(page.data.cursor, seq);

  // Un appareil en retard est refusé, un appareil à jour passe.
  const late = await call("POST", "/v1/changes", { key: owner, body: { changes: [{ id: s.id, base: 0, body: "{}" }] } });
  assert.deepEqual(late.data, { accepted: [], conflicts: [s.id] });
  const good = await call("POST", "/v1/changes", { key: owner, body: { changes: [{ id: s.id, base: seq, body: null }] } });
  assert.equal(good.data.accepted[0].seq, seq + 1);

  // Une fiche supprimée peut être recréée.
  const again = await call("POST", "/v1/changes", { key: owner, body: { changes: [{ id: s.id, base: 0, body: "{}" }] } });
  assert.equal(again.data.accepted.length, 1);
});

test("deux envois simultanés : un seul gagne", async () => {
  const s = score("Course");
  const { data } = await call("POST", "/v1/changes", { key: owner, body: { changes: [{ ...s, base: 0 }] } });
  const base0 = data.accepted[0].seq;
  const both = await Promise.all(["A", "B"].map((v) => call("POST", "/v1/changes", { key: owner, body: { changes: [{ id: s.id, base: base0, body: `"${v}"` }] } })));
  assert.equal(both.filter((b) => b.data.accepted.length === 1).length, 1);
  assert.equal(both.filter((b) => b.data.conflicts.length === 1).length, 1);
});

test("fichiers en plusieurs morceaux", async () => {
  const bytes = randomBytes(300_000);
  const hash = createHash("sha256").update(bytes).digest("hex");
  assert.deepEqual((await call("POST", "/v1/files/missing", { key: owner, body: { hashes: [hash] } })).data.missing, [hash]);
  await call("PUT", `/v1/files/${hash}/0?parts=2`, { key: owner, raw: bytes.subarray(0, 200_000) });
  assert.deepEqual((await call("POST", "/v1/files/missing", { key: owner, body: { hashes: [hash] } })).data.missing, [hash], "incomplet = manquant");
  await call("PUT", `/v1/files/${hash}/1?parts=2`, { key: owner, raw: bytes.subarray(200_000) });
  assert.deepEqual((await call("POST", "/v1/files/missing", { key: owner, body: { hashes: [hash] } })).data.missing, []);
  const parts = await Promise.all([0, 1].map((n) => fetch(new URL(`/v1/files/${hash}/${n}`, base), { headers: { authorization: `Bearer ${owner}` } }).then((r) => r.arrayBuffer())));
  assert.equal(createHash("sha256").update(Buffer.concat(parts.map((p) => Buffer.from(p)))).digest("hex"), hash);
  assert.equal((await call("GET", `/v1/files/${"0".repeat(64)}/0`, { key: owner })).status, 404);
});

test("la bibliothèque d'un proche est étanche", async () => {
  const { data } = await call("POST", "/v1/library", { key: owner, body: { name: "Léa" } });
  const guest = data.key;
  assert.equal((await call("GET", "/v1/changes?since=0", { key: guest })).data.changes.length, 0);
  assert.equal((await call("POST", "/v1/library", { key: guest, body: { name: "Autre" } })).status, 403);
  const info = await call("GET", "/v1/library", { key: guest });
  assert.equal(info.data.name, "Léa");
  assert.equal(info.data.owner, false);
});

test("pagination : tout arrive, dans l'ordre, sans doublon", async () => {
  const { data } = await call("POST", "/v1/library", { key: owner, body: { name: "Gros" } });
  const key = data.key;
  for (let n = 0; n < 6; n++) {
    await call("POST", "/v1/changes", { key, body: { changes: Array.from({ length: 80 }, (_, i) => ({ ...score(`${n}-${i}`), base: 0 })) } });
  }
  let cursor = 0, seen = [], more = true;
  while (more) {
    const { data: page } = await call("GET", `/v1/changes?since=${cursor}`, { key });
    seen.push(...page.changes.map((c) => c.seq));
    ({ cursor, more } = page);
  }
  assert.equal(seen.length, 480);
  assert.deepEqual(seen, [...seen].sort((a, b) => a - b));
  assert.equal(new Set(seen).size, 480);
});

test("les identifiants piégés sont refusés", async () => {
  for (const id of ["../etc", "score/../x", "autre/123", "score/A B", ""]) {
    assert.equal((await call("POST", "/v1/changes", { key: owner, body: { changes: [{ id, base: 0, body: "{}" }] } })).status, 400, id);
  }
});

test("remplacer le PDF d'une partition garde tout le reste", async () => {
  const id = randomUUID();
  const send = async (text) => {
    const bytes = Buffer.from(text), hash = createHash("sha256").update(bytes).digest("hex");
    await call("PUT", `/v1/files/${hash}/0?parts=1`, { key: owner, raw: bytes });
    return { hash, ext: "pdf", size: bytes.length };
  };
  const one = await send("%PDF un"), two = await send("%PDF deux");
  assert.equal((await call("PUT", `/v1/scores/${id}`, { key: owner, body: { title: "Valse", file: { hash: "f".repeat(64), ext: "pdf", size: 3 } } })).status, 409);
  assert.equal((await call("PUT", `/v1/scores/${id}`, { key: owner, body: { title: "Valse", composer: "Moi", file: one } })).data.state, "ajoutee");
  const row = (await call("GET", `/v1/records/score/${id}`, { key: owner })).data;
  await call("POST", "/v1/changes", { key: owner, body: { changes: [{ id: row.id, base: row.seq, body: JSON.stringify({ ...JSON.parse(row.body), title: "Valse n° 1", rating: 5, bookmarks: [] }) }] } });
  assert.equal((await call("PUT", `/v1/scores/${id}`, { key: owner, body: { title: "Valse", file: two } })).data.state, "remplacee");
  assert.equal((await call("PUT", `/v1/scores/${id}`, { key: owner, body: { title: "Valse", file: two } })).data.state, "identique");
  const end = JSON.parse((await call("GET", `/v1/records/score/${id}`, { key: owner })).data.body);
  assert.deepEqual([end.title, end.rating, end.composer, end.file, end.bookmarks], ["Valse n° 1", 5, "Moi", two, []]);
});

test("la page de dépôt s'affiche", async () => {
  const r = await fetch(new URL("/", base));
  assert.equal(r.status, 200);
  assert.match(await r.text(), /Déposer des partitions/);
});
