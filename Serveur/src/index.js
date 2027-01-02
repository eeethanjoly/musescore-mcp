// Serveur de synchronisation de Volti, pour Cloudflare Workers (offre gratuite).
//   D1 (DB)     : les fiches (partitions, setlists, annotations), numérotées dans l'ordre d'arrivée
//   KV (BLOBS)  : les fichiers (PDF, audio), rangés par empreinte SHA-256, coupés tous les 20 Mo
// Une bibliothèque = une clé secrète. Le serveur ne garde que l'empreinte de la clé.

import { dropPage } from "./page.js";

const MAX_BODY = 1_800_000;
const HASH = /^[0-9a-f]{64}$/;
const RECORD = /^(score|setlist|ink|stamp)(\/[a-z0-9-]{1,64}){1,3}$/;

// Chaque écriture vérifie elle-même que personne n'est passé avant : version attendue, ou fiche supprimée.
const WRITE = `
  INSERT INTO records (lib, id, seq, body)
  SELECT ?1, ?2, (SELECT COALESCE(MAX(seq), 0) + 1 FROM records WHERE lib = ?1), ?3
  WHERE NOT EXISTS (SELECT 1 FROM records WHERE lib = ?1 AND id = ?2 AND seq <> ?4 AND body IS NOT NULL)
  ON CONFLICT (lib, id) DO UPDATE SET seq = excluded.seq, body = excluded.body
  RETURNING id, seq`;

let ready;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (request.method === "GET" && url.pathname === "/") return dropPage();
      if (!url.pathname.startsWith("/v1/")) return fail(404, "Adresse inconnue.");
      ready ??= prepare(env.DB).catch((e) => { ready = undefined; throw e; });
      await ready;
      return await route(request, env, url);
    } catch (e) {
      if (e instanceof Refusal) return fail(e.status, e.message);
      const text = String(e?.message ?? e);
      if (/limit|quota|exceeded/i.test(text)) {
        return fail(429, "La limite gratuite du jour est atteinte chez Cloudflare. Réessaie demain.");
      }
      console.error(text);
      return fail(500, "Erreur du serveur de synchronisation.");
    }
  },
};

class Refusal extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

async function route(request, env, url) {
  const { pathname, searchParams } = url;
  const method = request.method;

  if (method === "GET" && pathname === "/v1/status") {
    const row = await env.DB.prepare("SELECT COUNT(*) AS n FROM libraries").first();
    return json({ app: "volti", claimed: row.n > 0 });
  }
  if (method === "POST" && pathname === "/v1/library") return createLibrary(request, env);

  const lib = await authenticate(request, env);

  if (method === "GET" && pathname === "/v1/library") {
    const [records, files] = await env.DB.batch([
      env.DB.prepare("SELECT COUNT(*) AS n FROM records WHERE lib = ?1 AND id LIKE 'score/%' AND body IS NOT NULL AND body NOT LIKE '%\"deletedAt\":%'").bind(lib.id),
      env.DB.prepare("SELECT COUNT(DISTINCT hash) AS n, COALESCE(SUM(bytes), 0) AS bytes FROM files WHERE lib = ?1").bind(lib.id),
    ]);
    return json({ name: lib.name, owner: !!lib.owner, scores: records.results[0].n, files: files.results[0].n, bytes: files.results[0].bytes });
  }
  if (pathname === "/v1/changes") {
    if (method === "GET") return changesSince(env, lib.id, Number(searchParams.get("since") ?? 0));
    if (method === "POST") return acceptChanges(request, env, lib.id);
  }
  const target = pathname.match(/^\/v1\/scores\/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$/);
  if (method === "PUT" && target) return putScore(request, env, lib.id, target[1]);
  if (method === "GET" && pathname.startsWith("/v1/records/")) {
    const id = pathname.slice("/v1/records/".length);
    const row = await env.DB.prepare("SELECT id, seq, body FROM records WHERE lib = ?1 AND id = ?2").bind(lib.id, id).first();
    return row ? json(row) : fail(404, "Fiche inconnue.");
  }
  if (method === "POST" && pathname === "/v1/files/missing") {
    const { hashes } = await body(request);
    if (!Array.isArray(hashes) || hashes.length > 90 || !hashes.every((h) => HASH.test(h))) throw new Refusal(400, "Liste de fichiers invalide.");
    return json({ missing: await missing(env, lib.id, hashes) });
  }
  const file = pathname.match(/^\/v1\/files\/([0-9a-f]{64})\/(\d{1,3})$/);
  if (file) {
    const [, hash, part] = file;
    const key = `${lib.id}/${hash}/${part}`;
    if (method === "GET") {
      const value = await env.BLOBS.get(key, { type: "stream" });
      if (!value) return fail(404, "Ce fichier n'est pas encore arrivé sur le serveur.");
      return new Response(value, { headers: { "content-type": "application/octet-stream", "cache-control": "no-store" } });
    }
    if (method === "PUT") {
      const parts = Number(searchParams.get("parts") ?? 1);
      if (!(parts >= 1 && parts <= 500 && Number(part) < parts)) throw new Refusal(400, "Découpage invalide.");
      const data = await request.arrayBuffer();
      if (data.byteLength > 25 * 1024 * 1024) throw new Refusal(413, "Morceau trop gros.");
      await env.BLOBS.put(key, data);
      await env.DB.prepare("INSERT OR REPLACE INTO files (lib, hash, part, parts, bytes) VALUES (?1, ?2, ?3, ?4, ?5)")
        .bind(lib.id, hash, Number(part), parts, data.byteLength).run();
      return json({ ok: true });
    }
  }
  return fail(404, "Adresse inconnue.");
}

// --- Bibliothèques ---------------------------------------------------------

async function createLibrary(request, env) {
  const { name } = await body(request);
  const auth = request.headers.get("authorization");
  const id = crypto.randomUUID().replaceAll("-", "") + crypto.randomUUID().replaceAll("-", "").slice(0, 8);
  const key = id;
  const digest = await sha256(key);
  const label = String(name ?? "Bibliothèque").slice(0, 80);
  if (auth) {
    const owner = await authenticate(request, env);
    if (!owner.owner) throw new Refusal(403, "Seul le premier appareil peut ouvrir une bibliothèque pour un proche.");
    await env.DB.prepare("INSERT INTO libraries (id, name, owner, created) VALUES (?1, ?2, 0, ?3)").bind(digest, label, Date.now()).run();
    return json({ key });
  }
  // Sans clé : seulement tant que personne ne s'est installé. Une seule requête, donc pas de course.
  const done = await env.DB.prepare(
    "INSERT INTO libraries (id, name, owner, created) SELECT ?1, ?2, 1, ?3 WHERE NOT EXISTS (SELECT 1 FROM libraries)"
  ).bind(digest, label, Date.now()).run();
  if (done.meta.changes !== 1) throw new Refusal(403, "Ce serveur a déjà un propriétaire. Demande-lui un code d'invitation.");
  return json({ key });
}

async function authenticate(request, env) {
  const key = (request.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (key.length < 16 || key.length > 200) throw new Refusal(401, "Clé de bibliothèque absente.");
  const lib = await env.DB.prepare("SELECT id, name, owner FROM libraries WHERE id = ?1").bind(await sha256(key)).first();
  if (!lib) throw new Refusal(401, "Clé de bibliothèque inconnue.");
  return lib;
}

// --- Fiches ----------------------------------------------------------------

async function changesSince(env, lib, since) {
  if (!Number.isFinite(since) || since < 0) throw new Refusal(400, "Position invalide.");
  const { results } = await env.DB.prepare(
    "SELECT id, seq, body FROM records WHERE lib = ?1 AND seq > ?2 ORDER BY seq LIMIT 201"
  ).bind(lib, since).all();
  // On coupe aussi au poids, pour ne jamais fabriquer une réponse énorme.
  const changes = [];
  let weight = 0;
  for (const row of results) {
    if (changes.length === 200 || (changes.length > 0 && weight > 4_000_000)) break;
    weight += row.body?.length ?? 0;
    changes.push(row);
  }
  return json({ changes, cursor: changes.length ? changes.at(-1).seq : since, more: changes.length < results.length });
}

async function acceptChanges(request, env, lib) {
  const { changes } = await body(request);
  if (!Array.isArray(changes) || changes.length > 100) throw new Refusal(400, "Envoi invalide.");
  for (const c of changes) {
    if (typeof c.id !== "string" || !RECORD.test(c.id)) throw new Refusal(400, "Fiche invalide.");
    if (c.body != null && (typeof c.body !== "string" || c.body.length > MAX_BODY)) throw new Refusal(413, "Fiche trop grosse.");
  }
  if (!changes.length) return json({ accepted: [], conflicts: [] });
  const statement = env.DB.prepare(WRITE);
  const results = await env.DB.batch(changes.map((c) => statement.bind(lib, c.id, c.body ?? null, Number(c.base ?? 0))));
  const accepted = [], conflicts = [];
  results.forEach((r, i) => {
    if (r.results.length) accepted.push({ id: r.results[0].id, seq: r.results[0].seq });
    else conflicts.push(changes[i].id);
  });
  return json({ accepted, conflicts });
}

/// Dépose une partition, ou remplace seulement son PDF si elle existe déjà :
/// titre, annotations, signets et réglages faits sur l'iPad ne bougent pas.
async function putScore(request, env, lib, id) {
  const { title, composer, file, kit } = await body(request);
  const valid = (f) => f && HASH.test(f.hash) && /^[a-z0-9]{1,8}$/.test(f.ext) && f.size > 0;
  if (!valid(file) || (kit && !valid(kit))) throw new Refusal(400, "Fichier invalide.");
  if ((await missing(env, lib, kit ? [file.hash, kit.hash] : [file.hash])).length) throw new Refusal(409, "Envoie d'abord le fichier.");
  const key = `score/${id}`;
  for (let attempt = 0; attempt < 5; attempt++) {
    const row = await env.DB.prepare("SELECT seq, body FROM records WHERE lib = ?1 AND id = ?2").bind(lib, key).first();
    let score, state;
    if (row?.body) {
      score = JSON.parse(row.body);
      if (score.file?.hash === file.hash && !kit) return json({ state: "identique" });
      score.file = file;
      // Le paquet (son et mesures) est déballé par l'iPad à l'ouverture.
      if (kit) score.kit = kit;
      state = "remplacee";
    } else {
      score = { id, title: String(title ?? "Sans titre").slice(0, 300), composer: String(composer ?? "").slice(0, 200), addedAt: Date.now(), file, ...(kit && { kit }) };
      state = "ajoutee";
    }
    const done = await env.DB.prepare(WRITE).bind(lib, key, JSON.stringify(score), row?.seq ?? 0).all();
    if (done.results.length) return json({ state });
  }
  throw new Refusal(409, "Cette partition change en ce moment. Réessaie.");
}

async function missing(env, lib, hashes) {
  if (!hashes.length) return [];
  const marks = hashes.map((_, i) => `?${i + 2}`).join(",");
  const { results } = await env.DB.prepare(
    `SELECT hash FROM files WHERE lib = ?1 AND hash IN (${marks}) GROUP BY hash HAVING COUNT(*) = MAX(parts)`
  ).bind(lib, ...hashes).all();
  const present = new Set(results.map((r) => r.hash));
  return hashes.filter((h) => !present.has(h));
}

// --- Outils ----------------------------------------------------------------

async function prepare(db) {
  await db.batch([
    db.prepare("CREATE TABLE IF NOT EXISTS libraries (id TEXT PRIMARY KEY, name TEXT NOT NULL, owner INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL)"),
    db.prepare("CREATE TABLE IF NOT EXISTS records (lib TEXT NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL, body TEXT, PRIMARY KEY (lib, id))"),
    db.prepare("CREATE UNIQUE INDEX IF NOT EXISTS records_by_seq ON records (lib, seq)"),
    db.prepare("CREATE TABLE IF NOT EXISTS files (lib TEXT NOT NULL, hash TEXT NOT NULL, part INTEGER NOT NULL, parts INTEGER NOT NULL, bytes INTEGER NOT NULL, PRIMARY KEY (lib, hash, part))"),
  ]);
}

async function body(request) {
  try { return (await request.json()) ?? {}; } catch { throw new Refusal(400, "Requête illisible."); }
}

async function sha256(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function json(value) {
  return new Response(JSON.stringify(value), { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
}

function fail(status, error) {
  return new Response(JSON.stringify({ error }), { status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
}
