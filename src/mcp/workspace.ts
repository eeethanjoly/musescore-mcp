import fs from 'node:fs';
import { spawn } from 'node:child_process';
import { timeline } from './music.js';
import { join, resolve, relative, isAbsolute, dirname, extname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomUUID, createHash } from 'node:crypto';
import { temp, withOperation } from './operation.js';
export { temp };
import { ecrireJson, ecrireTexte, lireJson } from './files.js';
import { runMuseScore } from '../service/review-engine.js';
import { writeScoreArchive } from '../service/editorial-score.js';
import { archive, check, parse, score, summary, xml } from './score.js';

import { validateConfig, validateJournal, versionInfo } from './guard.js';
import type { z } from 'zod';
export const config = validateConfig(
  lireJson(fileURLToPath(new URL('../../reglages.json', import.meta.url))),
);
import { revision } from './revision.js';
export { revision };
import { progress } from './guard.js';
let waiting = 0;
export const hash = (b: Buffer) => createHash('sha256').update(b).digest('hex');
export function inside(root: string, f: string) {
  const rel = relative(resolve(root), resolve(f));
  return (
    !isAbsolute(rel) &&
    rel !== '..' &&
    !rel.startsWith('..\\') &&
    !rel.startsWith('../') &&
    !rel.includes(':')
  );
}
export function local(...parts: string[]) {
  const base = resolve(config.travail),
    p = resolve(base, ...parts);
  check(inside(base, p), 'Chemin refusé');
  let current = p;
  while (true) {
    const st = fs.lstatSync(current, { throwIfNoEntry: false });
    if (st)
      check(
        !st.isSymbolicLink() &&
          resolve(fs.realpathSync.native(current)).toLowerCase() === current.toLowerCase(),
        'Lien interdit',
      );
    if (current === base) break;
    current = dirname(current);
  }
  return p;
}
export function read(file: string, max = 50 * 1024 * 1024) {
  const st = fs.statSync(file);
  check(st.isFile() && st.size > 0 && st.size <= max, 'Fichier absent, vide ou trop volumineux');
  const fd = fs.openSync(file, 'r');
  try {
    const start = fs.fstatSync(fd, { bigint: true });
    check(start.isFile() && start.size === BigInt(st.size), 'Fichier modifié pendant l’ouverture');
    const b = Buffer.alloc(st.size);
    let offset = 0;
    while (offset < b.length) {
      const n = fs.readSync(fd, b, offset, b.length - offset, offset);
      check(n, 'Fichier tronqué en cours de lecture');
      offset += n;
    }
    const end = fs.fstatSync(fd, { bigint: true });
    check(
      end.size === start.size && end.mtimeNs === start.mtimeNs && end.ctimeNs === start.ctimeNs,
      'Fichier modifié pendant la lecture',
    );
    return b;
  } finally {
    fs.closeSync(fd);
  }
}
export function original(path: string) {
  check(
    isAbsolute(path) && !path.slice(2).includes(':') && config.lecture.some((dir) => inside(dir, path)),
    'Utilisez un dossier de lecture autorisé',
  );
  check(!path.split(/[\\/]/).some((p) => p === '..' || p.endsWith(' ') || p.endsWith('.')), 'Chemin ambigu');
  let current = resolve(path);
  while (!config.lecture.some((dir) => resolve(dir).toLowerCase() === current.toLowerCase())) {
    check(
      !fs.lstatSync(current).isSymbolicLink() && dirname(current) !== current,
      'Lien de lecture interdit',
    );
    current = dirname(current);
  }
  const file = fs.realpathSync.native(path);
  check(
    config.lecture.some((dir) => inside(dir, path) && inside(dir, file)),
    'Chemin hors du dossier autorisé',
  );
  return read(file);
}
export function locked<T>(signal: AbortSignal, fn: () => Promise<T>) {
  progress('Position dans cette session · ' + ++waiting);
  return withOperation(local, signal, fn).finally(() => {
    waiting--;
  });
}
export async function run(
  dir: string,
  args: string[],
  signal: AbortSignal,
  executable = config.musescore,
  timeoutMs = Math.max(300000, config.delai),
) {
  const result = await runMuseScore({ executable, args, cwd: dir, signal, timeoutMs });
  check(result.code === 0, 'Conversion interrompue (code ' + result.code + ')');
  return result.output;
}

export async function convert(
  b: Buffer,
  ext: string,
  signal: AbortSignal,
  input = 'mscz',
  args: string[] = [],
) {
  const dir = temp(),
    file = join(dir, 'source.' + input),
    out = join(dir, 'sortie.' + ext);
  ecrireTexte(file, b);
  await run(dir, [...args, '-o', out, file], signal);
  check(hash(read(file)) === hash(b), 'Conflit de copie');
  return { dir, out };
}
export async function pages(b: Buffer, signal: AbortSignal, resolution = 90) {
  const { dir } = await convert(b, 'png', signal, 'mscz', ['-r', String(resolution)]);
  const files = fs
    .readdirSync(dir)
    .filter((f) => /^sortie-\d+\.png$/.test(f))
    .sort((a, b) => a.localeCompare(b, 'fr', { numeric: true }));
  check(
    files.length > 0 && files.length <= 150 && files.every((f, i) => parseInt(f.slice(7)) === i + 1),
    'Pages absentes ou incomplètes',
  );
  return files.map((f) => join(dir, f));
}
export type Version = z.infer<typeof versionInfo>;
export type State = ReturnType<typeof validateJournal>;
export function verify(s: State) {
  check(hash(original(s.original)) === s.empreinte, 'Conflit avec l’original, réimporter');
  for (const o of s.ouvertures ?? [])
    check(
      hash(read(local(s.id, o.fichier))) === o.sha256,
      'Conflit de relecture, importer la copie modifiée depuis Entrées',
    );
}
export function journal(id: string) {
  check(/^[0-9a-f-]{36}$/.test(id), 'Identifiant incorrect');
  const s = lireJson(local(id, 'suivi.json')) as State;
  check(s?.id === id, 'Partition inconnue');
  return validateJournal(s);
}
export function expected(s: State, n: number | undefined) {
  check(
    n === s.versions.length,
    'VERSION — Version attendue obligatoire ou dépassée. Relire la version ' + s.versions.length + '.',
  );
}
export function state(id: string) {
  const s = journal(id);
  verify(s);
  return s;
}
export function history(id: string) {
  const s = journal(id);
  let conflit: string | undefined;
  try {
    verify(s);
  } catch {
    conflit =
      'Source déplacée ou relecture modifiée. Historique en lecture seule. Rétablir la source ou créer une copie liée.';
  }
  return {
    versions: s.versions,
    origine: s.origine,
    relectures: s.ouvertures?.map((o) => ({ fichier: o.fichier, version: o.version })),
    version: s.versions.length,
    conflit,
    statut: s.relecture ? 'à relire' : undefined,
  };
}
// Les restaurations historiques référencent un contenu, pas une nouvelle édition.
export function cursor(versions: Version[], n = versions.length) {
  while (n > 0) {
    const v = versions[n - 1];
    check(v, 'Version inconnue');
    if (!v.source) return n;
    check(Number.isInteger(v.source) && v.source > 0 && v.source < n, 'Parent de version invalide');
    n = v.source;
  }
  return 0;
}
export function parentVersion(versions: Version[], n = versions.length) {
  const current = cursor(versions, n);
  return versions[current - 1]?.parent ?? cursor(versions, current - 1);
}
export function restore(id: string, target?: number) {
  const s = state(id);
  const n = target ?? parentVersion(s.versions);
  check(n > 0, 'PREMIERE_VERSION — Aucune modification à annuler. Consulter l’historique.');
  return commit(s, version(s, n), 'Restauration', s.versions[n - 1].pages, n);
}
export function version(s: State, n = s.versions.length) {
  const v = s.versions[n - 1];
  check(v && Number.isInteger(n) && /^[a-f0-9]{64}$/.test(v.sha256), 'Version inconnue');
  const b = read(local(s.id, v.sha256 + '.mscz'));
  check(hash(b) === v.sha256, 'Copie modifiée en parallèle');
  return b;
}
export function commit(s: State, b: Buffer, action: string, count?: number, source?: number) {
  const path = local(s.id, 'suivi.json'),
    sha256 = hash(b);
  const previous = lireJson(path);
  check(s.versions.length ? JSON.stringify(previous) === JSON.stringify(s) : !previous, 'Conflit de version');
  if (s.versions.length) version(s);
  score(b);
  const f = local(s.id, sha256 + '.mscz');
  if (!fs.existsSync(f)) ecrireTexte(f, b);
  check(hash(read(f)) === sha256, 'Copie illisible');
  verify(s);
  check(JSON.stringify(lireJson(path)) === JSON.stringify(previous), 'Conflit pendant la sauvegarde');
  s.schema = 2;
  s.versions.push({
    parent: source ? parentVersion(s.versions, source) : cursor(s.versions),
    action,
    sha256,
    date: new Date().toISOString(),
    pages: count,
    source,
  });
  validateJournal(s);
  ecrireJson(path, s);
  return {
    id: s.id,
    version: s.versions.length,
    sha256,
    pages: count,
    statut: s.relecture ? 'à relire' : undefined,
  };
}
export async function openCopy(id: string, prepare = false) {
  const s = state(id),
    b = version(s),
    fichier = 'Relecture-' + randomUUID() + '.mscz',
    file = local(id, fichier);
  ecrireTexte(file, b);
  check(hash(read(file)) === hash(b), 'Erreur de copie');
  const output = {
    fichier: file,
    version: s.versions.length,
    etat: prepare ? 'copie préparée' : 'lancement demandé',
    ouvertureConfirmee: false,
    controle: prepare ? undefined : 'Vérifier le nom de la copie dans la fenêtre MuseScore.',
  };
  if (prepare) {
    verify(s);
    version(s);
    return output;
  }
  verify(s);
  version(s);
  await new Promise<void>((ok, fail) => {
    const child = spawn(config.musescore, [file], { shell: false, stdio: 'ignore', detached: true });
    child.once('error', () => fail(Error('Ouverture impossible, copie conservée')));
    child.once('spawn', () => {
      child.unref();
      ok();
    });
  });
  (s.ouvertures ??= []).push({ fichier, sha256: hash(b), version: s.versions.length });
  ecrireJson(local(id, 'suivi.json'), s);
  return output;
}
export async function recognize(input: Buffer, signal: AbortSignal) {
  check(
    fs.existsSync(config.audiveris),
    'Audiveris absent. Installer la version Windows si souhaité et indiquer son exécutable dans reglages.json.',
  );
  check(input.toString('ascii', 0, 5) === '%PDF-', 'PDF invalide');
  const dir = temp(),
    file = join(dir, 'partition.pdf');
  ecrireTexte(file, input);
  await run(dir, ['-batch', '-export', '-output', dir, '--', file], signal, config.audiveris);
  check(hash(read(file)) === hash(input), 'Conflit PDF');
  const outputs = fs
    .readdirSync(dir, { recursive: true, encoding: 'utf8' })
    .filter((f) => /\.(mxl|musicxml)$/i.test(f));
  check(outputs.length === 1, 'Audiveris doit fournir un seul MusicXML. Relire le projet de reconnaissance.');
  return { data: read(local(dir, outputs[0])), format: extname(outputs[0]).slice(1).toLowerCase() };
}
export async function importer(fichier: string, signal: AbortSignal) {
  const b = original(fichier),
    ext = extname(fichier).slice(1).toLowerCase();
  const s: State = {
    id: randomUUID(),
    original: resolve(fichier),
    empreinte: hash(b),
    relecture: ext === 'pdf',
    versions: [],
  };
  let native: Buffer = b;
  if (ext === 'mscz') {
    const checked = score(b);
    native = writeScoreArchive(checked.entries);
  } else {
    let input: Buffer = b,
      format = ext;
    if (ext === 'pdf') {
      const found = await recognize(b, signal);
      input = found.data;
      format = found.format;
    }
    if (['xml', 'musicxml', 'mscx'].includes(format)) {
      const root = parse(input);
      check(
        (ext === 'mscx' ? ['museScore'] : ['score-partwise', 'score-timewise']).includes(root.tagName),
        'Racine XML inattendue',
      );
      input = Buffer.from(xml(root));
    } else if (format === 'mxl') {
      const z = archive(input);
      for (const [k, v] of z) {
        if (k.endsWith('/')) continue;
        check(/\.(xml|musicxml)$/i.test(k) || k === 'mimetype', 'Contenu MXL inattendu');
        if (k !== 'mimetype') z.set(k, Buffer.from(xml(parse(v))));
      }
      const container = z.get('META-INF/container.xml');
      check(container, 'Conteneur MXL absent');
      const names = Array.from(parse(container).getElementsByTagName('rootfile')).map((e) =>
        e.getAttribute('full-path'),
      );
      check(names.length === 1 && names[0] && z.has(names[0]), 'Racine MXL ambiguë ou externe');
      check(
        ['score-partwise', 'score-timewise'].includes(parse(z.get(names[0])!).tagName),
        'Contenu MXL inattendu',
      );
      input = writeScoreArchive(z);
    } else
      check(
        ['mid', 'midi'].includes(ext) && b.toString('ascii', 0, 4) === 'MThd',
        'Format non reconnu ou Audiveris indisponible',
      );
    native = read((await convert(input, 'mscz', signal, format)).out);
  }
  const detail = summary(score(native));
  const images = await pages(native, signal);
  signal.throwIfAborted();
  return {
    ...commit(s, native, 'Import', images.length),
    ...detail,
    mesuresDouteuses: s.relecture
      ? { aRelire: '1 à ' + detail.mesures, anomalies: timeline(score(native)).issues }
      : undefined,
    empreinteOriginal: s.empreinte,
  };
}
export async function diagnostic(signal: AbortSignal) {
  const present = fs.existsSync(config.musescore);
  const version = present
    ? ((await run(local(), ['--version'], signal))
        .match(/^\s*MuseScore\s*\d*\s+\d+(?:\.\d+){1,4}\b/im)?.[0]
        .trim() ?? null)
    : null;
  return {
    revision,
    musescore: config.musescore,
    lecture: config.lecture.filter((dir) => typeof dir === 'string' && isAbsolute(dir)),
    travail: config.travail,
    delai: Number.isFinite(config.delai) ? config.delai : null,
    present,
    version,
    pdf: fs.existsSync(config.audiveris),
    basic: fs.existsSync(resolve(dirname(config.musescore), '../sound/MS Basic.sf3')),
    banques: fs.existsSync(config.instruments)
      ? fs
          .readdirSync(config.instruments, { withFileTypes: true })
          .filter((d) => d.isDirectory() && !d.name.startsWith('.'))
          .map((d) => ({
            nom: d.name,
            instruments: fs
              .readdirSync(join(config.instruments, d.name), { withFileTypes: true })
              .filter((i) => i.isDirectory() && !i.name.startsWith('.'))
              .map((i) => i.name),
          }))
      : [],
    son: 'MS Basic à confirmer par export. Banques installées distinctes du moteur actif.',
  };
}
