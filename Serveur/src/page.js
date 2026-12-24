// Page de dépôt pour l'ordinateur : on y glisse des PDF, ils arrivent sur l'iPad.

export function dropPage() {
  return new Response(html, {
    headers: {
      "content-type": "text/html; charset=utf-8",
      "referrer-policy": "no-referrer",
      "x-frame-options": "DENY",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; form-action 'none'; base-uri 'none'",
    },
  });
}

const html = `<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Volti, déposer des partitions</title>
<style>
  :root { --bleu: #2a4b9b; --rouge: #d8402b; --encre: #1a1d24; --gris: #5c6270; --fond: #f3f4f7; --page: #fff; --trait: #d5d8e0; }
  @media (prefers-color-scheme: dark) { :root { --bleu: #9db4f5; --rouge: #ff8069; --encre: #eceef3; --gris: #a3a9b8; --fond: #14161b; --page: #1d2027; --trait: #343945; } }
  * { box-sizing: border-box; }
  body { margin: 0; min-height: 100vh; background: var(--fond); color: var(--encre); font: 16px/1.5 system-ui, "Segoe UI", sans-serif; }
  main { max-width: 640px; margin: 0 auto; padding: 48px 24px; }
  h1 { font: 600 34px/1.15 Georgia, "Times New Roman", serif; margin: 0 0 8px; }
  p { margin: 0 0 24px; color: var(--gris); max-width: 52ch; }
  .zone { display: block; border: 2px dashed var(--trait); border-radius: 14px; background: var(--page); padding: 52px 24px; text-align: center; cursor: pointer; transition: border-color .15s; }
  .zone:hover, .zone.over, .zone:focus-within { border-color: var(--bleu); }
  .zone strong { display: block; font-size: 19px; }
  .zone span { color: var(--gris); }
  .zone input { position: absolute; opacity: 0; width: 1px; height: 1px; }
  ul { list-style: none; margin: 24px 0 0; padding: 0; }
  li { display: grid; grid-template-columns: 1fr auto; gap: 4px 16px; padding: 12px 0; border-top: 1px solid var(--trait); }
  li b { font-weight: 600; overflow-wrap: anywhere; }
  li i { font-style: normal; color: var(--gris); }
  li.ok i { color: var(--bleu); } li.ko i { color: var(--rouge); }
  form { display: flex; gap: 8px; flex-wrap: wrap; }
  form input { flex: 1 1 260px; min-width: 0; font: inherit; color: inherit; background: var(--page); border: 1px solid var(--trait); border-radius: 10px; padding: 11px 14px; }
  button { font: inherit; font-weight: 600; line-height: 1; color: var(--page); background: var(--bleu); border: 0; border-radius: 10px; padding: 13px 20px; cursor: pointer; }
  button.lien { background: none; color: var(--gris); font-weight: 400; padding: 0; text-decoration: underline; text-underline-offset: 3px; }
  :focus-visible { outline: 3px solid var(--bleu); outline-offset: 2px; }
  [hidden] { display: none !important; }
  @media (prefers-reduced-motion: reduce) { * { transition: none !important; } }
</style>
</head>
<body>
<main>
  <h1>Déposer des partitions</h1>
  <section id="login" hidden>
    <p>Colle la clé de ta bibliothèque. Dans Volti sur l'iPad : Réglages, Synchronisation, « Déposer depuis un ordinateur ».</p>
    <form id="form"><input id="key" type="password" autocomplete="off" aria-label="Clé de la bibliothèque" placeholder="Clé de la bibliothèque" required><button>Ouvrir</button></form>
    <p id="refus" role="alert" style="color:var(--rouge);margin-top:12px"></p>
  </section>
  <section id="depot" hidden>
    <p id="etat">Les PDF déposés ici apparaissent sur tes iPad à la prochaine synchronisation.</p>
    <label class="zone" id="zone"><strong>Glisse tes PDF ici</strong><span>ou clique pour les choisir</span><input id="files" type="file" accept="application/pdf,.pdf" multiple></label>
    <ul id="liste" aria-live="polite"></ul>
    <p style="margin-top:28px"><button id="sortir" class="lien" type="button">Oublier la clé sur cet ordinateur</button></p>
  </section>
</main>
<script>
const $ = (id) => document.getElementById(id);
const PART = 20 * 1024 * 1024;
const COMPOSERS = "albeniz albinoni bach bartok beethoven berlioz bizet brahms bruckner burgmuller chopin clementi corelli couperin czerny debussy diabelli dvorak einaudi faure franck gershwin grieg haendel handel haydn joplin kuhlau liszt mahler mendelssohn monteverdi mozart moussorgski pachelbel paganini petzold piazzolla poulenc prokofiev purcell rachmaninov rachmaninoff rameau ravel rodrigo rossini saint-saens satie scarlatti schubert schumann scriabine shostakovich sibelius sor strauss stravinsky tarrega tchaikovski tchaikovsky telemann tiersen verdi villa-lobos vivaldi wagner yiruma zimmer".split(" ");
const memo = { get() { try { return localStorage.getItem("volti-cle") || ""; } catch { return ""; } }, set(v) { try { v ? localStorage.setItem("volti-cle", v) : localStorage.removeItem("volti-cle"); } catch {} } };
let key = new URLSearchParams(location.hash.slice(1)).get("cle") || memo.get();
history.replaceState(null, "", location.pathname);

async function call(method, path, body, raw) {
  const r = await fetch(path, { method, headers: { authorization: "Bearer " + key, ...(raw ? {} : { "content-type": "application/json" }) }, body: raw ? body : body && JSON.stringify(body) });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw Object.assign(new Error(data.error || "Erreur " + r.status), { status: r.status });
  return data;
}
async function count() {
  const info = await call("GET", "/v1/library");
  $("etat").textContent = "Bibliothèque « " + info.name + " » : " + info.scores + (info.scores > 1 ? " partitions" : " partition") + ". Les PDF déposés ici apparaissent sur tes iPad à la prochaine synchronisation.";
}
async function start() {
  if (!key) { $("login").hidden = false; $("key").focus(); return; }
  try {
    await count();
    memo.set(key);
    $("login").hidden = true; $("depot").hidden = false;
  } catch (e) {
    // Une panne de réseau ne doit pas faire oublier la clé.
    if (e.status === 401) { key = ""; memo.set(""); }
    $("key").value = key; $("login").hidden = false; $("refus").textContent = e.status ? e.message : "Le serveur ne répond pas. Vérifie ta connexion et réessaie.";
  }
}
$("form").addEventListener("submit", (e) => { e.preventDefault(); key = $("key").value.trim(); $("refus").textContent = ""; start(); });
$("sortir").addEventListener("click", () => { memo.set(""); location.reload(); });

const hex = (b) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
async function derived(text) {
  const b = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))).slice(0, 16);
  b[6] = (b[6] & 15) | 128; b[8] = (b[8] & 63) | 128;
  const h = hex(b);
  return h.slice(0, 8) + "-" + h.slice(8, 12) + "-" + h.slice(12, 16) + "-" + h.slice(16, 20) + "-" + h.slice(20);
}
function guess(name) {
  let t = name.replace(/\\.pdf$/i, "").replace(/_/g, " ").replace(/^IMSLP\\d+[-_ ]*(PMLP\\d+[-_ ]*)?/, "").replace(/\\s*\\(\\d+\\)\\s*$/, "").replace(/\\s+/g, " ").trim();
  const isComposer = (s) => { const w = s.normalize("NFD").replace(/[\\u0300-\\u036f]/g, "").toLowerCase().split(/[^a-z0-9-]+/); return w.length <= 5 && w.some((x) => COMPOSERS.includes(x)); };
  const p = t.split(/ [-–—] /).map((s) => s.trim()).filter(Boolean);
  if (p.length > 1 && isComposer(p[0])) return { title: p.slice(1).join(" - "), composer: p[0] };
  if (p.length > 1 && isComposer(p.at(-1))) return { title: p.slice(0, -1).join(" - "), composer: p.at(-1) };
  return { title: t || "Sans titre", composer: "" };
}
async function send(file) {
  const li = document.createElement("li"), b = document.createElement("b"), i = document.createElement("i");
  b.textContent = file.name; i.textContent = "Lecture…"; li.append(b, i); $("liste").prepend(li);
  try {
    if (!/\\.pdf$/i.test(file.name)) throw new Error(/\\.msc[zx]$/i.test(file.name) ? "Convertis-le d'abord avec le script MuseScore" : "Ce n'est pas un PDF");
    const data = await file.arrayBuffer();
    if (new TextDecoder().decode(data.slice(0, 1024)).indexOf("%PDF") < 0) throw new Error("Ce fichier n'est pas un vrai PDF");
    const hash = hex(await crypto.subtle.digest("SHA-256", data));
    const { missing } = await call("POST", "/v1/files/missing", { hashes: [hash] });
    if (missing.length) {
      const parts = Math.max(1, Math.ceil(data.byteLength / PART));
      for (let n = 0; n < parts; n++) {
        i.textContent = parts > 1 ? "Envoi " + (n + 1) + " sur " + parts + "…" : "Envoi…";
        await call("PUT", "/v1/files/" + hash + "/" + n + "?parts=" + parts, data.slice(n * PART, (n + 1) * PART), true);
      }
    }
    const id = await derived("depot:" + hash);
    const body = { id, ...guess(file.name), addedAt: Date.now(), file: { hash, ext: "pdf", size: data.byteLength } };
    const r = await call("POST", "/v1/changes", { changes: [{ id: "score/" + id, base: 0, body: JSON.stringify(body) }] });
    li.className = "ok"; i.textContent = r.conflicts.length ? "Déjà dans ta bibliothèque" : "Envoyé";
  } catch (e) { li.className = "ko"; i.textContent = e.message; }
}
async function sendAll(list) { for (const f of list) await send(f); await count().catch(() => {}); }
$("files").addEventListener("change", (e) => { sendAll([...e.target.files]); e.target.value = ""; });
const zone = $("zone");
addEventListener("dragover", (e) => { e.preventDefault(); zone.classList.add("over"); });
addEventListener("dragleave", (e) => { if (!e.relatedTarget) zone.classList.remove("over"); });
addEventListener("drop", (e) => { e.preventDefault(); zone.classList.remove("over"); if (!$("depot").hidden) sendAll([...e.dataTransfer.files]); });
start();
</script>
</body>
</html>`;
