import { val, type Score, score, check, xml, kids, one, credits } from './score.js';
import fs from 'node:fs';
import { ecrireTexte } from './files.js';
import { pages, hash, local, read } from './workspace.js';
import { timeline } from './music.js';
import { picture, positions } from './media.js';
import { compareEditorialScores } from '../service/editorial-score.js';
import { remove } from './edit.js';
function musical(s: Score) {
  const clean = (e: typeof s.body) => {
    const c = e.cloneNode(true) as typeof e;
    for (const name of [
      'LayoutBreak',
      'eid',
      'offset',
      'autoplace',
      'visible',
      'minDistance',
      'color',
      'userStretch',
      'leadingSpace',
      'trailingSpace',
      'systemLock',
    ])
      Array.from(c.getElementsByTagName(name)).forEach(remove);
    return xml(c);
  };
  return [kids(s.body, 'Part').map(clean), ...s.measures.map((ms) => ms.map(clean))];
}
export function compare(before: Buffer, after: Buffer, debut = 1, offset = 0) {
  const a = score(before),
    b = score(after),
    aa = musical(a),
    bb = musical(b);
  const musique: { portee: number; mesure: number }[] = [];
  const parts = (s: Score) =>
    kids(s.body, 'Part').map((p, i) => ({
      id: p.getAttribute('id') || String(i + 1),
      nom: val(p, 'trackName'),
    }));
  const old = parts(a),
    next = parts(b);
  const instruments = [...new Set([...old, ...next].map((p) => p.id))].flatMap((id) => {
    const avant = old.find((p) => p.id === id)?.nom,
      apres = next.find((p) => p.id === id)?.nom;
    return avant === apres
      ? []
      : [
          {
            id,
            avant,
            apres,
            action: avant === undefined ? 'ajout' : apres === undefined ? 'retrait' : 'renommage',
          },
        ];
  });
  for (let i = 1; i < Math.max(aa.length, bb.length); i++)
    for (let j = 0; j < Math.max(aa[i]?.length ?? 0, bb[i]?.length ?? 0); j++)
      if (aa[i]?.[j] !== bb[i]?.[j]) musique.push({ portee: i, mesure: j + 1 });
  const detail = compareEditorialScores(before, '.mscz', after, '.mscz', { allowEditorialChanges: true });
  const ta = timeline(a),
    tb = timeline(b);
  const map = (t: typeof ta) =>
    new Map(t.events.map((z) => [[z.bar, z.staff, z.voice, z.beat.toFixed(6)].join('/'), z]));
  const left = map(ta),
    right = map(tb);
  const changements = [...new Set([...left.keys(), ...right.keys()])]
    .flatMap((key) => {
      const x = left.get(key),
        y = right.get(key),
        e = (x ?? y)!;
      if (e.bar < debut) return [];
      const notes = (z: typeof x) =>
        z ? kids(z.e, 'Note').map((n) => ({ pitch: val(n, 'pitch'), tpc: val(n, 'tpc') })) : [];
      const from = notes(x),
        to = notes(y);
      if (x && y && JSON.stringify(from) === JSON.stringify(to) && x.length === y.length) return [];
      return [
        {
          action: !x ? 'ajout' : !y ? 'suppression' : 'modification',
          mesure: e.bar,
          portee: e.staff,
          voix: e.voice,
          temps: e.beat,
          avant: from.map((n) => n.pitch),
          apres: to.map((n) => n.pitch),
          orthographe: [from, to],
          durees: [x?.length, y?.length],
        },
      ];
    })
    .sort((x, y) => x.mesure - y.mesure || x.temps - y.temps);
  return {
    changements: changements.slice(offset, offset + 100),
    total: changements.length,
    suite: offset + 100 < changements.length ? offset + 100 : undefined,
    instruments,
    musique,
    identique: !musique.length && JSON.stringify(aa[0]) === JSON.stringify(bb[0]),
    apparence: {
      style: !(a.entries.get('score_style.mss') ?? Buffer.alloc(0)).equals(
        b.entries.get('score_style.mss') ?? Buffer.alloc(0),
      ),
      credits: [credits(a), credits(b)],
      sauts: [a, b].map((s) =>
        s.measures[0].flatMap((m, i) => kids(m, 'LayoutBreak').map((e) => [i + 1, e.textContent?.trim()])),
      ),
    },
    differences: detail.differences.slice(0, 20),
    limites: detail.limitations,
  };
}
// Conserver seulement les pages du rapport livré. Un rendu identique réutilise la même preuve.
export function savePreviews(id: string, files: string[]) {
  return files.map((file) => {
    const data = read(local(file)),
      digest = hash(data);
    const dest = local(id, 'Apercus', digest + '.png');
    if (!fs.existsSync(dest)) ecrireTexte(dest, data);
    check(hash(read(dest)) === digest, 'Aperçu de contrôle altéré');
    return dest;
  });
}
export async function inspect(b: Buffer, signal: AbortSignal, perLine?: number, target?: number) {
  const s = score(b),
    t = timeline(s),
    files = await pages(b, signal),
    { rects } = await positions(b, signal);
  const images: Buffer[] = [],
    problems = [...t.issues],
    lines: { page: number; mesures: number[]; y: number; bas: number }[] = [];
  if (target && files.length !== target)
    problems.push('Pagination : ' + files.length + ' au lieu de ' + target);
  if (rects.length !== s.measures[0].length) problems.push('Repérage incomplet ou mesures regroupées');
  for (const r of rects) {
    check(r.page <= files.length, 'Page de mesure absente');
    const last = lines.at(-1);
    if (last && last.page === r.page && Math.abs(last.y - r.y) < 2) {
      last.mesures.push(r.mesure);
      last.bas = Math.max(last.bas, r.y + r.h);
    } else {
      if (last && last.page === r.page && r.y < last.bas)
        problems.push('Collision de systèmes possible page ' + r.page + ', mesure ' + r.mesure);
      lines.push({ page: r.page, mesures: [r.mesure], y: r.y, bas: r.y + r.h });
    }
  }
  for (const l of lines) {
    if (l.mesures.length === 1 && rects.length > 1)
      problems.push('Mesure isolée page ' + l.page + ', mesure ' + l.mesures[0]);
    if (perLine && l.mesures.length !== Math.min(perLine, s.measures[0].length - l.mesures[0] + 1))
      problems.push('Nombre de mesures inattendu page ' + l.page + ' à partir de ' + l.mesures[0]);
  }
  for (const [i, f] of files.entries()) {
    const p = await picture(f);
    if (i < 6) images.push(p.image);
    if (i === 0 && p.ecartFilet !== null && p.ecartFilet >= 0 && p.ecartFilet < 5)
      problems.push('Collision possible avec le filet du bandeau, page 1');
    if (Math.min(p.gauche, p.droite, p.haut, p.bas) < 6)
      problems.push('Bord atteint ou texte coupé page ' + (i + 1));
    const n = lines.filter((l) => l.page === i + 1).length;
    if (!n || (files.length > 1 && n === 1) || p.encre / (p.largeur * p.hauteur) < 0.005)
      problems.push('Page presque vide ' + (i + 1));
  }
  return {
    pages: files.length,
    lignes: lines,
    problemes: problems,
    notes: t.hits.length + t.graces,
    notesControlees: t.hits.length,
    notesAgrement: t.graces,
    images,
    apercus: files,
    limites:
      'Contrôle des bords et systèmes. Vérifier les glyphes, textes et collisions locales à l’œil. Six premières pages jointes, voir pour les suivantes.',
  };
}
