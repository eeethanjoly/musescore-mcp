import fs from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { ecrireJson, ecrireTexte, lireJson } from './files.js';
import {
  local,
  hash,
  read,
  original,
  journal,
  state,
  version,
  expected,
  commit,
  temp,
  pages,
  convert,
  verify,
  type State,
} from './workspace.js';
import { validateJournal } from './guard.js';
import { score, check, credits, kids, val, xml, summary, one } from './score.js';
import { compare } from './inspect.js';
import { timeline, compareHits } from './music.js';
import { edit, operation } from './edit.js';
const titles = new Map<string, string>();
function knownTitle(s: State) {
  const digest = s.versions.at(-1)!.sha256;
  const data = version(s);
  let title = titles.get(digest);
  if (!title) {
    title = credits(score(data)).title || 'Sans titre';
    if (titles.size >= 256) titles.delete(titles.keys().next().value!);
    titles.set(digest, title);
  }
  return s.origine?.nom || title;
}
export function recent(search = '', since = '', offset = 0) {
  const items = [];
  let illisibles = 0;
  for (const dir of fs.readdirSync(local(), { withFileTypes: true })) {
    if (!dir.isDirectory() || !z.string().uuid().safeParse(dir.name).success) continue;
    try {
      const s = journal(dir.name),
        last = s.versions.at(-1)!;
      if (last.date < since) continue;
      const titre = knownTitle(s);
      if (titre.toLocaleLowerCase().includes(search.toLocaleLowerCase()))
        items.push({ id: s.id, titre, date: last.date, version: s.versions.length });
    } catch {
      illisibles++;
    }
  }
  items.sort((a, b) => b.date.localeCompare(a.date) || a.id.localeCompare(b.id));
  return {
    illisibles,
    avertissement: illisibles
      ? 'Certaines copies sont illisibles. Vérifier les journaux et les sauvegardes en lecture seule.'
      : undefined,
    copies: items.slice(offset, offset + 20),
    suite: items.length > offset + 20 ? offset + 20 : undefined,
    total: items.length,
    choix: 'Choisir la copie par son identifiant.',
  };
}
const dangerous = new Set([
  'transposer',
  'silence',
  'supprimer_note',
  'supprimer_instrument',
  'supprimer_mesures',
  'retirer_fin_vide',
  'ajouter_instrument',
  'ajouter_mesures',
  'metrique',
  'tonalite',
  'reprise',
  'cle',
]);
export function preview(id: string, ops: z.infer<typeof operation>[], n: number) {
  const s = state(id);
  expected(s, n);
  const old = version(s),
    next = edit(old, ops),
    diff = compare(old, next);
  const count = (b: Buffer) => summary(score(b));
  const a = count(old),
    b = count(next);
  return {
    simulation: true,
    version: n,
    validation: hash(Buffer.from(JSON.stringify([id, n, hash(old), ops, hash(next)]))),
    confirmationRequise: ops.some((o) => dangerous.has(o.type)),
    portees: [...new Set(diff.musique.map((m) => m.portee))],
    zones: diff.musique,
    instruments: diff.instruments,
    changements: diff.changements,
    total: diff.total,
    bilan: {
      notes: [a.notes, b.notes],
      mesures: [a.mesures, b.mesures],
      parties: [a.instruments, b.instruments],
    },
    operations: ops.map((o) => o.type),
  };
}
export function backup(id: string) {
  const s = state(id),
    token = randomUUID(),
    dir = temp();
  const files: Record<string, string> = {};
  const save = (name: string, data: Buffer) => {
    ecrireTexte(join(dir, name), data);
    files[name] = hash(data);
  };
  for (let i = 1; i <= s.versions.length; i++) {
    const buf = version(s, i),
      name = hash(buf) + '.mscz';
    if (!files[name]) save(name, buf);
  }
  for (const o of s.ouvertures ?? []) save(o.fichier, read(local(id, o.fichier)));
  if (fs.existsSync(local('Styles')))
    for (const name of fs.readdirSync(local('Styles')))
      if (/^[a-zA-Z0-9_-]{1,60}\.json$/.test(name)) save('Styles/' + name, read(local('Styles', name)));
  save('suivi.json', read(local(id, 'suivi.json')));
  ecrireJson(join(dir, 'inventaire.json'), { schema: 1, files });
  for (const [name, digest] of Object.entries(files))
    check(hash(read(join(dir, name))) === digest, 'Sauvegarde incomplète');
  verify(s);
  fs.mkdirSync(local('Sauvegardes'), { recursive: true });
  fs.renameSync(dir, local('Sauvegardes', token));
  return {
    sauvegarde: token,
    versions: s.versions.length,
    fichiers: Object.keys(files).length,
    limite: 'Copie locale. Conserver aussi une sauvegarde indépendante du disque.',
  };
}
export function recoverCopy(token: string, source?: string) {
  check(z.string().uuid().safeParse(token).success, 'Identifiant de sauvegarde incorrect');
  const root = local('Sauvegardes', token),
    dir = temp();
  const manifest = z
    .strictObject({ schema: z.literal(1), files: z.record(z.string(), z.string().regex(/^[a-f0-9]{64}$/)) })
    .parse(lireJson(local(root, 'inventaire.json')));
  const msg = 'Sauvegarde incomplète ou modifiée';
  for (const [name, h] of Object.entries(manifest.files)) {
    check(
      /^(?:[a-f0-9]{64}\.mscz|suivi\.json|Relecture-[a-f0-9-]{36}\.mscz|Styles\/[a-zA-Z0-9_-]{1,60}\.json)$/.test(
        name,
      ),
      msg,
    );
    const data = read(local(root, name));
    check(hash(data) === h, msg);
    if (name.endsWith('.mscz')) score(data);
    ecrireTexte(join(dir, name), data);
  }
  const s = validateJournal(lireJson(join(dir, 'suivi.json')));
  for (const v of s.versions) check(manifest.files[v.sha256 + '.mscz'] === v.sha256, msg);
  for (const o of s.ouvertures ?? []) check(manifest.files[o.fichier] === o.sha256, msg);
  s.original = source ?? s.original;
  check(hash(original(s.original)) === s.empreinte, 'Choisir le fichier d’origine de même empreinte');
  const id = randomUUID();
  s.origine = { id: s.id, version: s.versions.length, nom: 'Restauration ' + token.slice(0, 8) };
  s.id = id;
  s.schema = 2;
  ecrireJson(join(dir, 'suivi.json'), s);
  fs.renameSync(dir, local(id));
  return {
    id,
    version: s.versions.length,
    styles: 'Styles conservés dans le dossier restauré sans remplacer les profils actifs.',
  };
}
export const branchRequest = z.strictObject({
  versionAttendue: z.number().int().positive(),
  versionParent: z.number().int().positive(),
  nom: z.string().trim().min(1).max(100),
  relecture: z
    .string()
    .regex(/^Relecture-[a-f0-9-]{36}\.mscz$/i)
    .optional(),
  fichier: z.string().optional(),
  sourceRetrouvee: z.string().optional(),
  mesures: z.array(z.number().int().positive()).min(1).max(150).optional(),
  validation: z.string().optional(),
});
export async function branch(id: string, a: z.infer<typeof branchRequest>, signal: AbortSignal) {
  const s = journal(id);
  expected(s, a.versionAttendue);
  const before = version(s, a.versionParent);
  check(!(a.fichier && a.relecture), 'Choisir un fichier ou une relecture');
  if (a.relecture)
    check(
      s.ouvertures?.some((o) => o.fichier === a.relecture && (!o.version || o.version === a.versionParent)),
      'Relecture inconnue pour cette version',
    );
  const input = () => (a.fichier ? original(a.fichier) : a.relecture ? read(local(id, a.relecture)) : before);
  const data = input(),
    b = score(data),
    base = score(before);
  let candidate: Buffer = data;
  if (a.mesures) {
    check(
      ![base, b].some(
        (x) =>
          x.body.getElementsByTagName('Spanner').length ||
          x.measures[0].length !== base.measures[0].length ||
          x.staves.length !== base.staves.length,
      ),
      'Liaisons ou structure incompatible. Comparer la relecture entière.',
    );
    check(
      JSON.stringify(kids(base.body, 'Part').map(xml)) === JSON.stringify(kids(b.body, 'Part').map(xml)),
      'Instruments différents',
    );
    for (const m of new Set(a.mesures))
      for (const [i, ms] of base.measures.entries()) {
        const e = ms[m - 1];
        check(e, 'Mesure absente');
        const next = base.root.ownerDocument!.importNode(b.measures[i][m - 1], true);
        e.parentNode!.replaceChild(next, e);
      }
    candidate = base.pack();
  }
  const validation = hash(
    Buffer.from(
      JSON.stringify([
        id,
        a.versionAttendue,
        a.versionParent,
        a.nom,
        a.mesures,
        hash(before),
        hash(data),
        hash(candidate),
      ]),
    ),
  );
  if (!a.validation) return { simulation: true, validation, ...compare(before, candidate) };
  check(a.validation === validation, 'Relecture modifiée. Refaire la comparaison.');
  const path = a.sourceRetrouvee ?? s.original;
  check(
    hash(original(path)) === s.empreinte,
    'Source déplacée. Fournir sourceRetrouvee avec la même empreinte.',
  );
  const target: State = {
    id: randomUUID(),
    original: path,
    empreinte: s.empreinte,
    relecture: s.relecture,
    versions: [],
    origine: { id, version: a.versionParent, nom: a.nom },
  };
  const intended = timeline(score(candidate)),
    round = timeline(score(read((await convert(candidate, 'mscz', signal)).out)));
  check(
    !intended.issues.length &&
      !round.issues.length &&
      !compareHits(intended.hits, round.hits, false, true).ecarts,
    'Relecture musicale incohérente',
  );
  const images = await pages(candidate, signal);
  check(hash(data) === hash(input()), 'Relecture modifiée');
  expected(journal(id), a.versionAttendue);
  signal.throwIfAborted();
  return { ...commit(target, candidate, 'Branche de relecture', images.length), origine: target.origine };
}
export function compact(b: Buffer, start: number, end: number, offset: number) {
  const s = score(b);
  check(end >= start && end <= s.measures[0].length && end - start < 16, 'Préciser de 1 à 16 mesures');
  const names = ['do', 'do♯', 'ré', 'mi♭', 'mi', 'fa', 'fa♯', 'sol', 'la♭', 'la', 'si♭', 'si'];
  const rows = timeline(s).events.filter((x) => x.bar >= start && x.bar <= end);
  const events = [];
  let bytes = 0;
  for (const x of rows.slice(offset)) {
    const item = {
      mesure: x.bar,
      portee: x.staff,
      voix: x.voice,
      temps: x.beat,
      duree: x.length,
      id: val(x.e, 'eid'),
      type: x.e.tagName,
      notes: kids(x.e, 'Note').map((n, i) => {
        const midi = Number(val(n, 'pitch')),
          tpc = Number(val(n, 'tpc') || 'NaN'),
          key = tpc - 13;
        const nom = Number.isInteger(tpc)
          ? ['fa', 'do', 'sol', 'ré', 'la', 'mi', 'si'][((key % 7) + 7) % 7] +
            (['𝄫', '♭', '', '♯', '𝄪'][Math.floor(key / 7) + 2] ?? '')
          : names[midi % 12];
        return {
          note: i + 1,
          id: val(n, 'eid'),
          midi,
          nom: nom + (Math.floor((midi - (Number.isInteger(tpc) ? Math.floor(key / 7) : 0)) / 12) - 1),
        };
      }),
    };
    bytes += Buffer.byteLength(JSON.stringify(item)) + 1;
    if (bytes > 24000) {
      check(events.length, 'Événement trop long. Lire en XML.');
      break;
    }
    events.push(item);
  }
  return {
    debut: start,
    fin: end,
    evenements: events,
    total: rows.length,
    suite: offset + events.length < rows.length ? offset + events.length : undefined,
  };
}
