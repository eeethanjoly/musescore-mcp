import { DOMParser, XMLSerializer, type Element as E, type Node as N } from '@xmldom/xmldom';
import { unzipScoreArchive } from '../service/score-input.js';
import { writeScoreArchive } from '../service/editorial-score.js';
export type { E };
export function check(value: unknown, reason: string): asserts value {
  if (!value) throw Error(reason);
}
export const kids = (n: N, tag?: string) =>
  Array.from(n.childNodes ?? []).filter((c): c is E => c.nodeType === 1 && (!tag || c.nodeName === tag));
export const one = (e: N, t: string) => kids(e, t)[0] as E | undefined;
export const val = (e: N, t: string) => one(e, t)?.textContent?.trim() ?? '';
export const xml = (n: N) => new XMLSerializer().serializeToString(n);
export function parse(b: Buffer | string) {
  const s = typeof b === 'string' ? b : new TextDecoder('utf-8', { fatal: true }).decode(b);
  check(
    !s.includes('<!ENTITY') && !s.includes('\0') && !s.includes('<![' + 'IGNORE'),
    'Entité ou caractère interdit',
  );
  const doc = new DOMParser({
    onError: () => {
      throw Error('XML invalide');
    },
  }).parseFromString(s, 'application/xml');
  check(doc.documentElement, 'XML vide');
  if (doc.doctype) {
    check(
      !doc.doctype.internalSubset &&
        ['score-partwise', 'score-timewise', 'container'].includes(doc.doctype.name),
      'DTD interdite',
    );
    doc.removeChild(doc.doctype);
  }
  let count = 0;
  function secure(e: E, depth: number) {
    check(depth < 100 && ++count <= 500000, 'XML trop complexe');
    check(
      !['Image', 'image', 'linkPath', 'audioFile', 'include', 'xi:include', 'script'].includes(e.tagName),
      'Ressource externe ou image non admise',
    );
    if (e.tagName === 'chordDescriptionFile')
      check(!/[\\/:]/.test(e.textContent ?? ''), 'Fichier externe interdit');
    for (const c of kids(e)) secure(c, depth + 1);
  }
  secure(doc.documentElement, 0);
  return doc.documentElement;
}
export function archive(b: Buffer) {
  const entries = unzipScoreArchive(b);
  const uniqueNames = new Set<string>();
  for (const name of entries.keys()) {
    const lower = name.toLowerCase();
    check(
      !uniqueNames.has(lower) &&
        name.length < 512 &&
        !name.split('/').some((k) => k.endsWith('.') || k.endsWith(' ') || /[\x00-\x1f]/.test(k)),
      'Membre ZIP ambigu',
    );
    uniqueNames.add(lower);
  }
  for (const [name, data] of entries) {
    if (/\.(mscx|xml|musicxml|mss|svg)$/i.test(name)) {
      const root = parse(data);
      if (root.ownerDocument?.doctype) entries.set(name, Buffer.from(xml(root)));
    }
    if (name.endsWith('.json')) {
      const json = JSON.parse(data.toString());
      if (name === 'audiosettings.json') {
        function validate(x: unknown, level = 0) {
          check(level < 60, 'Réglages audio trop complexes');
          if (!x || typeof x !== 'object') return;
          for (const [key, value] of Object.entries(x)) {
            if (key === 'resourceMeta')
              check(
                ['fluid_soundfont', 'muse_sampler', 'muse_plugin', 'musesampler'].includes(value?.type),
                'Extension audio tierce refusée',
              );
            validate(value, level + 1);
          }
        }
        validate(json);
      }
    }
  }
  return entries;
}
export function score(b: Buffer) {
  const entries = archive(b),
    names = [...entries.keys()].filter((k) => !k.includes('/') && k.endsWith('.mscx'));
  check(names.length === 1, 'Il faut une partition principale unique');
  const container = entries.get('META-INF/container.xml');
  if (container) {
    const paths = Array.from(parse(container).getElementsByTagName('rootfile')).map((e) =>
      e.getAttribute('full-path'),
    );
    check(
      paths.length > 0 &&
        paths.includes(names[0]) &&
        paths.every(
          (p) => p && (entries.has(p) || p === 'Thumbnails/thumbnail.png' || p === 'audiosettings.json'),
        ),
      'Conteneur natif incohérent',
    );
  }
  const root = parse(entries.get(names[0])!),
    body = one(root, 'Score');
  check(root.tagName === 'museScore' && body, 'Partition MuseScore absente');
  const staves = kids(body, 'Staff'),
    measures = staves.map((s) => kids(s, 'Measure'));
  check(
    measures[0]?.length && measures.every((m) => m.length === measures[0].length),
    'Portées ou mesures incohérentes',
  );
  function pack() {
    entries.delete('Thumbnails/thumbnail.png');
    entries.set(names[0], Buffer.from(xml(root)));
    return writeScoreArchive(entries);
  }
  return { entries, root, body, staves, measures, pack };
}
export type Score = ReturnType<typeof score>;
export function credits(s: Score) {
  const meta = (name: string) =>
    kids(s.body, 'metaTag')
      .find((t) => t.getAttribute('name') === name)
      ?.textContent?.trim() ?? '';
  const header = kids(s.staves[0], 'VBox').flatMap((f) => kids(f, 'Text'));
  const text = (role: string) =>
    val(header.find((t) => val(t, 'style').toLowerCase() === role) ?? s.root, 'text');
  const sub = text('subtitle');
  return {
    title: text('title') || meta('workTitle'),
    subtitle: sub.includes('___') ? '' : sub || meta('subtitle'),
    composer: text('composer') || meta('composer'),
    arranger: text('arranger') || meta('arranger'),
    copyright: meta('copyright'),
  };
}
export function summary(s: Score, from?: number, to = from) {
  const armures = s.measures.map((ms, i) => {
    let current = 0,
      initiale = 0,
      active = 0;
    const changements: { mesure: number; armure: number }[] = [];
    for (const [j, m] of ms.entries()) {
      if (j + 1 > (to ?? ms.length)) break;
      for (const k of Array.from(m.getElementsByTagName('KeySig'))) {
        current = Number(val(k, 'concertKey') || val(k, 'accidental'));
        if (j + 1 >= (from ?? 1)) changements.push({ mesure: j + 1, armure: current });
      }
      if (!j) initiale = current;
      if (j + 1 === (from ?? 1)) active = current;
    }
    return { portee: i + 1, initiale, active, changements };
  });
  const total = s.body.getElementsByTagName('Note').length;
  const grace = Array.from(s.body.getElementsByTagName('Chord')).reduce(
    (n, c) =>
      n +
      (kids(c).some(
        (e) => e.tagName.startsWith('grace') || ['acciaccatura', 'appoggiatura'].includes(e.tagName),
      )
        ? kids(c, 'Note').length
        : 0),
    0,
  );
  if (from)
    check(
      to && from <= to && to <= s.measures[0].length && to - from < 16,
      'Intervalle de 1 à 16 mesures existantes requis',
    );
  return {
    ...credits(s),
    instruments: kids(s.body, 'Part').map(
      (p) => val(p, 'trackName') || one(p, 'Instrument')?.getAttribute('id'),
    ),
    mesures: s.measures[0].length,
    portees: s.staves.length,
    armure: armures[0].active,
    armures,
    notes: total,
    notesControlees: total - grace,
    notesAgrement: grace,
    detail: from
      ? s.measures.map((ms, i) => ({
          portee: i + 1,
          mesures: ms.slice(from - 1, to).map((m, j) => ({
            mesure: from + j,
            voix: kids(m, 'voice').map((v, k) => ({
              voix: k + 1,
              evenements: kids(v).map((e, l) => ({
                rang: l + 1,
                type: e.tagName,
                id: val(e, 'eid'),
                xml: xml(e),
              })),
            })),
          })),
        }))
      : undefined,
  };
}
