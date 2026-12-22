import { playback, eventTimes } from './playback.js';
import { clientError, progress } from './guard.js';
import { config, revision } from './workspace.js';
import fs from 'node:fs';
import { dropPart, partStaves } from './edit.js';
import { kids, one, xml } from './score.js';
import { join, dirname, relative } from 'node:path';
import { randomUUID } from 'node:crypto';
import { createCanvas, loadImage } from '@napi-rs/canvas';
import { inspectMp3, inspectPdf } from '../service/media-inspect.js';
import { read, local, hash, convert, run, temp, pages, version, state, verify } from './workspace.js';
import { check, parse, score, val } from './score.js';
import { timeline, compareHits, midiHits, musicXmlHits } from './music.js';
import { ecrireJson, ecrireTexte, lireJson } from './files.js';
export type Zone = { x: number; y: number; largeur: number; hauteur: number };
export async function picture(file: string | Buffer, zone?: Zone) {
  const data = typeof file === 'string' ? read(file) : file;
  check(
    data.toString('ascii', 1, 4) === 'PNG' && data.readUInt32BE(16) * data.readUInt32BE(20) <= 25000000,
    'PNG invalide ou trop grand',
  );
  const img = await loadImage(data);
  const { x, y, largeur: w, hauteur: h } = zone ?? { x: 0, y: 0, largeur: img.width, hauteur: img.height };
  check(x >= 0 && y >= 0 && x + w <= img.width && y + h <= img.height, 'Zone hors page');
  const canvas = createCanvas(w, h),
    ctx = canvas.getContext('2d');
  ctx.fillStyle = 'white';
  ctx.fillRect(0, 0, w, h);
  ctx.drawImage(img, -x, -y);
  const { data: pix } = ctx.getImageData(0, 0, w, h);
  const rows = new Uint32Array(h);
  let left = w,
    right = 0,
    top = h,
    bottom = 0,
    ink = 0;
  for (let i = 0; i < w * h; i++)
    if (pix[i * 4] < 205) {
      const x = i % w,
        y = Math.floor(i / w);
      rows[y]++;
      left = Math.min(left, x);
      right = Math.max(right, x);
      top = Math.min(top, y);
      bottom = Math.max(bottom, y);
      ink++;
    }
  if (!zone) check(ink > 10, 'Page vide');
  const rules = Array.from(rows, (n, y) => (n > w * 0.5 && y < h * 0.15 ? y : -1)).filter((y) => y >= 0);
  const line = rules.at(-1);
  const gap = line !== undefined ? rows.subarray(line + 1).findIndex((n) => n > 1) : null;
  return {
    ecartFilet: rules.length >= 2 ? gap : null,
    image: canvas.toBuffer('image/png'),
    largeur: w,
    hauteur: h,
    gauche: left,
    droite: w - right - 1,
    haut: top,
    bas: h - bottom - 1,
    encre: ink,
  };
}
const renders = new Map<string, Buffer[]>();
function signature() {
  const dirs = [
    config.musescore,
    join(dirname(config.musescore), '../fonts'),
    join(process.env.SystemRoot ?? 'C:/Windows', 'Fonts'),
    join(process.env.LOCALAPPDATA ?? '', 'Microsoft/Windows/Fonts'),
  ];
  return dirs.map((d) => {
    const stat = fs.statSync(d, { throwIfNoEntry: false });
    if (!stat) return [d, null];
    if (!stat.isDirectory()) return [d, stat.size, stat.mtimeMs];
    return [
      d,
      fs
        .readdirSync(d)
        .filter((f) => /\.(ttf|otf|ttc)$/i.test(f))
        .map((f) => [f, fs.statSync(join(d, f), { throwIfNoEntry: false })?.mtimeMs]),
    ];
  });
}
export async function view(id: string, page: number, signal: AbortSignal, zone?: Zone) {
  const s = state(id),
    b = version(s);
  const key = hash(Buffer.from(JSON.stringify([hash(b), revision, 90, signature()])));
  let buffers = renders.get(key);
  const cache = !!buffers;
  if (!buffers) {
    const files = await pages(b, signal);
    buffers = files.map((f) => read(f));
    const size = (items: Buffer[]) => items.reduce((sum, v) => sum + v.length, 0);
    const cap = 48 * 1024 * 1024;
    if (size(buffers) <= cap) {
      while (
        renders.size &&
        ([...renders.values()].reduce((n, x) => n + size(x), 0) + size(buffers) > cap || renders.size >= 5)
      )
        renders.delete(renders.keys().next().value!);
      renders.set(key, buffers);
    }
  }
  check(buffers[page - 1], 'Page inconnue. Ce rendu comporte ' + buffers.length + ' page(s).');
  const { image, ...dims } = await picture(buffers[page - 1], zone);
  verify(s);
  version(s);
  signal.throwIfAborted();
  return { page, pages: buffers.length, cache, ...dims, images: [image] };
}
export async function positions(b: Buffer, signal: AbortSignal) {
  const root = parse(read((await convert(b, 'mpos', signal)).out));
  const rects = Array.from(root.getElementsByTagName('element')).map((e, i) => {
    const attr = (k: string) => {
      const n = Number(e.getAttribute(k));
      check(
        e.getAttribute(k)?.trim() &&
          Number.isFinite(n) &&
          n >= 0 &&
          (!['sx', 'sy'].includes(k) || n > 0) &&
          (k !== 'page' || Number.isInteger(n)),
        'Géométrie de mesure incomplète',
      );
      return n;
    };
    return {
      mesure: i + 1,
      page: attr('page') + 1,
      x: attr('x'),
      y: attr('y'),
      w: attr('sx'),
      h: attr('sy'),
    };
  });
  check(rects.length, 'Repères de mesures absents');
  try {
    const times = eventTimes(Array.from(root.getElementsByTagName('event')));
    const plan = playback(score(b));
    if (plan.secondes === null || plan.ordre.length !== times.length)
      return { rects, duree: null, limite: plan.raison ?? 'Nombre de repères différent du parcours' };
    if (times.at(-1)! >= plan.secondes) return { rects, duree: null, limite: 'Fin musicale ambiguë' };
    return { rects, duree: plan.secondes, limite: undefined };
  } catch {
    return { rects, duree: null, limite: 'Chronologie non vérifiable' };
  }
}
export function wav(b: Buffer) {
  const str = (i: number) => b.toString('ascii', i, i + 4);
  check(str(0) === 'RIFF' && str(8) === 'WAVE' && b.readUInt32LE(4) + 8 === b.length, 'WAV tronqué');
  let rate = 0,
    channels = 0,
    frames = 0,
    peak = 0,
    clippedSamples = 0,
    sum = 0;
  for (let i = 12; i + 8 <= b.length;) {
    const len = b.readUInt32LE(i + 4),
      start = i + 8;
    check(start + len <= b.length, 'Bloc WAV tronqué');
    if (str(i) === 'fmt ') {
      const type = b.readUInt16LE(start);
      check(
        (type === 3 || (type === 65534 && b.readUInt16LE(start + 24) === 3)) &&
          b.readUInt16LE(start + 14) === 32,
        'WAV flottant 32 bits requis',
      );
      channels = b.readUInt16LE(start + 2);
      rate = b.readUInt32LE(start + 4);
    }
    if (str(i) === 'data') {
      check(rate && channels && len % (4 * channels) === 0, 'Format WAV incohérent');
      for (let j = start; j < start + len; j += 4) {
        const amplitude = Math.abs(b.readFloatLE(j));
        check(Number.isFinite(amplitude), 'Échantillon invalide');
        if (amplitude >= 1) clippedSamples++;
        peak = Math.max(peak, amplitude);
        sum += amplitude * amplitude;
      }
      frames += len / (channels * 4);
    }
    i = start + len + (len % 2);
  }
  check(frames > 0, 'WAV sans signal');
  return {
    durationSeconds: frames / rate,
    peak,
    clippedSamples,
    silent: peak < 1e-5,
    rms: Math.sqrt(sum / (frames * channels)),
    channels,
    sampleRate: rate,
  };
}
export function couverture(warnings: string[]) {
  return !warnings.some((w) => /couverture des polices incomplète/i.test(w));
}
async function pdf(data: Buffer, count: number, signal: AbortSignal, refs: string[]) {
  const suspectes: number[] = [],
    titres: number[] = [];
  const result = await inspectPdf(data, { signal });
  check(result.pageCount === count, 'Pagination inattendue');
  check(
    result.fonts.length && result.fonts.every((f) => f.embedded),
    'Police non incorporée ou non vérifiable',
  );
  const { getDocument } = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const job = getDocument({ data: new Uint8Array(data), verbosity: 0, useSystemFonts: false });
  try {
    const doc = await job.promise;
    for (let i = 1; i <= count; i++) {
      signal.throwIfAborted();
      const p = await doc.getPage(i),
        viewport = p.getViewport({ scale: 1 });
      check(viewport.width * viewport.height < 12000000, 'Page démesurée');
      const c = createCanvas(Math.ceil(viewport.width), Math.ceil(viewport.height)),
        ctx = c.getContext('2d');
      await p.render({ canvas: c as never, canvasContext: ctx as never, viewport }).promise;
      const px = ctx.getImageData(0, 0, c.width, c.height).data;
      check(
        px.some((v, j) => j % 4 === 0 && v < 200),
        'Page vide ' + i,
      );
      const ref = await picture(refs[i - 1]);
      let ink = 0;
      for (let j = 0; j < px.length; j += 4) if (px[j] < 200) ink++;
      const ratio = ink / (c.width * c.height),
        expected = ref.encre / (ref.largeur * ref.hauteur);
      if (ratio < expected * 0.45 || ratio > expected * 2.5) suspectes.push(i);
      else if (expected < 0.005) titres.push(i);
      p.cleanup();
    }
  } finally {
    await job.destroy();
  }
  return {
    pages: count,
    couvertureComplete: couverture(result.warnings),
    pagesSuspectes: suspectes,
    pagesPeuEncrees: titres,
    polices: result.fonts.map((f) => f.name),
    avertissements: result.warnings,
  };
}
export async function audioFile(b: Buffer, ext: string, signal: AbortSignal, profile = 'MuseScore Basic') {
  const dir = temp(),
    src = join(dir, 'source.mscz'),
    out = join(dir, 'audio.' + ext),
    diff = join(dir, 'pistes.json');
  ecrireTexte(src, b);
  await run(dir, ['--sound-profile', profile, '--tracks-diff', diff, '-b', '192', '-o', out, src], signal);
  check(hash(read(src)) === hash(b), 'Conflit de copie');
  const data = read(out, 512 * 1024 * 1024);
  const stats = ext === 'wav' ? wav(data) : await inspectMp3(data, { signal });
  check(!stats.silent && stats.peak > 1e-5 && !stats.clippedSamples, 'Signal muet ou saturé');
  const tracks = lireJson(diff)?.newTracks ?? [];
  return { data, stats, tracks, diff };
}
export function separate(input: Buffer, index: number) {
  const s = score(input),
    parts = kids(s.body, 'Part');
  check(parts[index], 'Partie inconnue');
  check(
    ![...s.entries.keys()].some((k) => k.toLowerCase().startsWith('excerpts/')),
    'Parties déjà liées, détacher dans une copie avant extraction',
  );
  const keep = partStaves(s, index);
  const top = s.staves[0];
  if (!keep.includes(top)) {
    const ms = kids(keep[0], 'Measure');
    for (const [i, m] of s.measures[0].entries()) {
      for (const tag of ['startRepeat', 'endRepeat', 'LayoutBreak']) {
        if (!one(ms[i], tag)) for (const e of kids(m, tag)) ms[i].appendChild(e.cloneNode(true));
      }
      for (const v of kids(m, 'voice'))
        for (const e of kids(v)) {
          if (
            !['Tempo', 'SystemText', 'RehearsalMark'].includes(e.tagName) &&
            !(e.tagName === 'Spanner' && e.getAttribute('type') === 'Volta')
          )
            continue;
          const target = one(ms[i], 'voice')!;

          for (let prev = e.previousSibling; prev; prev = prev.previousSibling)
            check(
              !['Rest', 'Chord', 'location'].includes(prev.nodeName),
              'Indication système en milieu de mesure : extraction manuelle requise',
            );
          const equivalent = kids(target, e.tagName).some((item) => {
            for (let prev = item.previousSibling; prev; prev = prev.previousSibling)
              if (['Rest', 'Chord', 'location'].includes(prev.nodeName)) return false;
            return xml(item) === xml(e);
          });
          if (equivalent) continue;
          check(
            e.tagName !== 'Tempo' || !one(target, 'Tempo'),
            'Tempos incompatibles dans la partie ' + (index + 1) + ', mesure ' + (i + 1),
          );
          const anchor = kids(target).find((item) => ['Rest', 'Chord', 'location'].includes(item.tagName));
          target.insertBefore(e.cloneNode(true), anchor ?? null);
        }
    }
  }
  for (let i = parts.length - 1; i >= 0; i--) if (i !== index) dropPart(s, i);
  for (const [i, st] of keep.entries()) {
    const def = kids(parts[index], 'Staff')[i];
    st.setAttribute('id', String(i + 1));
    if (def.hasAttribute('id')) def.setAttribute('id', String(i + 1));
  }
  const data = s.pack();
  check(!timeline(score(data)).issues.length, 'Rythmes de partie à vérifier');
  return data;
}
export async function exportFiles(
  id: string,
  formats: string[],
  signal: AbortSignal,
  parts?: number[],
  muse = false,
) {
  if (!parts) return deliver(id, formats, signal, muse);
  const resultats = [];
  for (const n of new Set(parts)) {
    try {
      const r = await deliver(id, formats, signal, muse, n);
      resultats.push({ partie: n, ...r });
    } catch (e) {
      signal.throwIfAborted();
      resultats.push({ partie: n, statut: 'échoué', erreur: clientError(e) });
    }
  }
  return { id, resultats };
}
async function deliver(id: string, formats: string[], signal: AbortSignal, muse: boolean, part?: number) {
  const s = state(id),
    b = part ? separate(version(s), part - 1) : version(s),
    v = { ...s.versions.at(-1)! },
    dest = local(id, 'Exports', randomUUID());
  if (part) v.pages = (await pages(b, signal)).length;
  const results: Record<string, unknown>[] = [];
  let geometry: Awaited<ReturnType<typeof positions>> | undefined;
  let geometryChecked = false;
  const report = local(dest, 'bilan.json');
  const inventory: Record<string, unknown>[] = [];
  const record = () =>
    ecrireJson(report, { version: s.versions.length, partie: part ?? null, formats: inventory });
  fs.mkdirSync(dest, { recursive: true });
  record();
  for (const f of new Set(formats)) {
    signal.throwIfAborted();
    progress((part ? 'Partie ' + part + ' · ' : '') + 'Export ' + f.toUpperCase());
    try {
      let details: object = {},
        review = false;
      const files = new Map<string, Buffer>();
      const proofs = new Map<string, Buffer>();
      const retain = (source: string, name: string) => {
        if (!fs.existsSync(source)) return undefined;
        proofs.set(name, read(local(source), 1024 * 1024));
        return local(dest, f, name);
      };
      if (f === 'png') {
        const images = await pages(b, signal, 144);
        check(!v.pages || images.length === v.pages, 'Pagination inattendue');
        for (const [i, p] of images.entries()) {
          await picture(p);
          files.set('page-' + (i + 1) + '.png', read(p));
        }
      } else {
        let data: Buffer;
        if (f === 'mscz') {
          score(b);
          data = b;
        } else if (f === 'mp3' || f === 'wav') {
          let a = await audioFile(b, f, signal);
          const reference = retain(a.diff, 'pistes.json');
          let selected = reference;
          let preuveSon: object = {},
            confirmed = false;
          if (muse) {
            try {
              const test = await audioFile(b, f, signal, 'MuseSounds');
              const real = test.tracks.filter((t: any) => t.instrumentId !== 'metronome');
              confirmed =
                real.length > 0 &&
                real.every((t: any) => ['muse_sampler', 'musesampler'].includes(t.type)) &&
                hash(a.data) !== hash(test.data);
              const trial = retain(test.diff, 'pistes-essai.json');
              if (confirmed) selected = trial;
              preuveSon = {
                preuveReference: reference,
                reference: hash(a.data),
                essai: hash(test.data),
                preuveEssai: trial,
                museSounds: confirmed,
                information: confirmed
                  ? 'MuseSounds confirmé'
                  : 'MuseSounds non confirmé, rendu de base conservé',
              };
              if (confirmed) a = test;
            } catch (e) {
              signal.throwIfAborted();
              preuveSon = {
                museSounds: false,
                phase: 'Essai MuseSounds',
                cause: /Délai/.test(String(e))
                  ? 'Délai dépassé'
                  : /Signal/.test(String(e))
                    ? 'Signal audio invalide'
                    : 'Conversion ou lecture impossible',
                information: 'Échec MuseSounds, rendu de base conservé',
              };
            }
          }
          if (!geometryChecked) {
            geometryChecked = true;
            try {
              geometry = await positions(b, signal);
            } catch {
              signal.throwIfAborted();
            }
          }
          const basic =
            a.tracks.length &&
            a.tracks.every(
              (t: any) =>
                t.type === 'fluid_soundfont' && (t.name === 'MS Basic' || t.category === 'MS Basic'),
            );
          review =
            (!basic && !confirmed) ||
            geometry?.duree == null ||
            Math.abs(a.stats.durationSeconds - geometry.duree) > Math.max(4, geometry.duree * 0.06);
          details = {
            ...preuveSon,
            ...a.stats,
            dureePartition: geometry?.duree ?? null,
            queueSecondes: geometry?.duree == null ? null : a.stats.durationSeconds - geometry.duree,
            limiteTemps: geometry ? geometry.limite : 'Repérage indisponible',
            moteur: confirmed ? 'MuseSounds' : basic ? 'MS Basic' : 'non confirmé',
            pistes: a.tracks,
            preuve: selected,
          };
          data = a.data;
        } else {
          check(['pdf', 'mid', 'musicxml'].includes(f), 'Format inconnu');
          data = read((await convert(b, f, signal)).out);
          if (f === 'pdf') {
            const refs = await pages(b, signal);
            check(refs.length === (v.pages ?? refs.length), 'Pagination de référence différente');
            const control = await pdf(data, refs.length, signal, refs);
            review = !control.couvertureComplete || !!control.pagesSuspectes.length;
            details = control;
          } else {
            const seq = f === 'mid' ? playback(score(b)) : undefined;
            const diff = compareHits(
              seq?.hits ?? timeline(score(b)).hits,
              f === 'mid'
                ? midiHits(
                    data,
                    kids(score(b).body, 'Part').map((p) => val(p, 'trackName')),
                  )
                : musicXmlHits(data),
              f === 'mid',
            );
            review = !!diff.ecarts || diff.incertain || !!seq?.raison;
            details = { ...diff, limite: seq?.raison, mode: seq ? 'lecture' : 'écriture' };
          }
        }
        files.set('partition.' + f, data);
      }
      signal.throwIfAborted();
      verify(s);
      version(s);
      const stage = temp();
      for (const [name, data] of [...files, ...proofs]) {
        ecrireTexte(join(stage, name), data);
        check(hash(read(join(stage, name), 512 * 1024 * 1024)) === hash(data), 'Écriture incomplète');
      }
      fs.mkdirSync(dest, { recursive: true });
      const target = local(dest, f);
      check(!fs.existsSync(target), 'Destination déjà utilisée');
      const saved = {
        format: f,
        statut: review ? 'à vérifier' : 'réussi',
        details: JSON.parse(
          JSON.stringify(details, (_k, x) =>
            typeof x === 'string' && x.startsWith(dest) ? relative(dest, x) : x,
          ),
        ),
        fichiers: [...files, ...proofs].map(([name, value]) => ({
          nom: f + '/' + name,
          sha256: hash(value),
        })),
      };
      ecrireJson(join(stage, 'controle.json'), saved);
      fs.renameSync(stage, target);
      inventory.push(saved);
      results.push({
        format: f,
        statut: review ? 'à vérifier' : 'réussi',
        fichiers: [...files.keys()].map((name) => join(target, name)),
        ...details,
      });
    } catch (e) {
      signal.throwIfAborted();
      const failed = { format: f, statut: 'échoué', erreur: clientError(e) };
      results.push(failed);
      inventory.push(failed);
    }
    try {
      record();
    } catch {
      results.at(-1)!.avertissement = 'Bilan global incomplet, consulter le contrôle du format.';
    }
  }
  return {
    id,
    version: s.versions.length,
    bilan: report,
    resultats: results,
    relecture: s.relecture ? 'à relire' : undefined,
  };
}
