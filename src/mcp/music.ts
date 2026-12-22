import { check, kids, one, val, parse, type E, type Score } from './score.js';
import { parseMidi } from 'midi-file';
export const beats: Record<string, number> = {
  long: 16,
  breve: 8,
  whole: 4,
  half: 2,
  quarter: 1,
  eighth: 0.5,
  '16th': 0.25,
  '32nd': 0.125,
  '64th': 0.0625,
  '128th': 0.03125,
  '256th': 0.015625,
};
export function fraction(v: string) {
  const [a, b] = v.split('/').map(Number);
  return (a * 4) / b;
}
export type Hit = {
  part?: number;
  staff?: number;
  voice?: number;
  track?: number;
  channel?: number;
  pitch: number;
  start: number;
  length: number;
};
export function timeline(s: Score) {
  const hits: Hit[] = [],
    issues: string[] = [],
    events: {
      e: E;
      staff: number;
      bar: number;
      voice: number;
      beat: number;
      length: number;
      tuplet: boolean;
    }[] = [];
  const parts = kids(s.body, 'Part').flatMap((p, i) => kids(p, 'Staff').map(() => i + 1));
  const bars: { start: number; length: number }[] = [];
  let total = 0,
    graces = 0;
  for (const [i, ms] of s.measures.entries()) {
    let signature = 4,
      start = 0;
    for (const [j, m] of ms.entries()) {
      const time = m.getElementsByTagName('TimeSig')[0];
      if (time) signature = (4 * Number(val(time, 'sigN'))) / Number(val(time, 'sigD'));
      const expected = m.hasAttribute('len') ? fraction(m.getAttribute('len')!) : signature;
      if (!i) bars.push({ start, length: expected });
      if (!kids(m, 'voice').length)
        issues.push('Voix principale absente, portée ' + (i + 1) + ', mesure ' + (j + 1));
      for (const [k, v] of kids(m, 'voice').entries()) {
        let t = 0,
          played = false;
        const ratios: number[] = [];
        for (const e of kids(v)) {
          if (e.tagName === 'Tuplet')
            ratios.push(Number(val(e, 'normalNotes')) / Number(val(e, 'actualNotes')));
          if (e.tagName === 'endTuplet') ratios.pop();
          if (e.tagName === 'location' && val(e, 'fractions')) t += fraction(val(e, 'fractions'));
          if (!['Chord', 'Rest', 'MeasureRepeat'].includes(e.tagName)) continue;
          if (
            kids(e).some(
              (c) => c.tagName.startsWith('grace') || ['acciaccatura', 'appoggiatura'].includes(c.tagName),
            )
          ) {
            graces += kids(e, 'Note').length;
            continue;
          }
          const type = val(e, 'durationType');
          const length =
            type === 'measure' || e.tagName === 'MeasureRepeat'
              ? val(e, 'duration')
                ? fraction(val(e, 'duration'))
                : expected
              : beats[type] * (2 - 2 ** -Number(val(e, 'dots'))) * ratios.reduce((a, b) => a * b, 1);
          events.push({
            e,
            staff: i + 1,
            bar: j + 1,
            voice: k + 1,
            beat: t + 1,
            tuplet: ratios.length > 0,
            length,
          });
          for (const note of kids(e, 'Note')) {
            const pitch = Number(val(note, 'pitch')),
              tpc = Number(val(note, 'tpc'));
            if (
              pitch < 0 ||
              pitch > 127 ||
              !Number.isInteger(pitch) ||
              !val(note, 'pitch') ||
              !val(note, 'tpc') ||
              ((tpc - 14) * 7 - pitch) % 12 !== 0
            )
              issues.push(
                'Hauteur incohérente, portée ' + (i + 1) + ', mesure ' + (j + 1) + ', temps ' + (t + 1),
              );
            hits.push({ part: parts[i] ?? 1, staff: i + 1, voice: k + 1, pitch, start: start + t, length });
          }
          t += length;
          played = true;
        }
        if (!k && !played) issues.push('Voix principale vide, portée ' + (i + 1) + ', mesure ' + (j + 1));
        if (played && (!Number.isFinite(t + expected) || Math.abs(t - expected) > 1e-6 || ratios.length))
          issues.push(
            'Durée à relire, portée ' +
              (i + 1) +
              ', mesure ' +
              (j + 1) +
              ', voix ' +
              (k + 1) +
              ' (' +
              t +
              ' / ' +
              expected +
              ' noires)',
          );
      }
      start += expected;
    }
    total = Math.max(total, start);
  }
  return { hits, issues, events, total, bars, graces };
}
export function musicXmlHits(b: Buffer) {
  const root = parse(b),
    hits: Hit[] = [];
  check(root.tagName === 'score-partwise', 'MusicXML non reconnu');
  const definitions = Array.from(root.getElementsByTagName('score-part')).map((p) => p.getAttribute('id'));
  const list = kids(root, 'part');
  for (const [i, part] of list.entries()) {
    const index = definitions.length ? definitions.indexOf(part.getAttribute('id')) : i;
    const number = index < 0 || definitions.length !== new Set(definitions).size ? 0 : index + 1;
    let div = 1,
      start = 0;
    for (const m of kids(part, 'measure')) {
      let at = start,
        last = start,
        end = start;
      for (const e of kids(m)) {
        if (val(e, 'divisions')) div = Number(val(e, 'divisions'));
        const length = Number(val(e, 'duration')) / div;
        if (e.tagName === 'backup') at -= length;
        if (e.tagName === 'forward') at += length;
        if (e.tagName === 'note' && !one(e, 'grace')) {
          if (!one(e, 'chord')) {
            last = at;
            at += length;
          }
          const p = one(e, 'pitch');
          if (p)
            hits.push({
              ...(list.length > 1 || number !== 1 ? { part: number } : {}),
              pitch:
                12 * (1 + Number(val(p, 'octave'))) +
                [0, 2, 4, 5, 7, 9, 11]['CDEFGAB'.indexOf(val(p, 'step'))] +
                Number(val(p, 'alter')),
              length,
              start: last,
            });
        }
        end = Math.max(end, at);
      }
      start = end;
    }
  }
  return hits;
}
export function midiHits(b: Buffer, names: string[] = []) {
  const data = parseMidi(b),
    div = data.header.ticksPerBeat,
    hits: Hit[] = [];
  check(
    div &&
      data.tracks.length &&
      data.header.numTracks === data.tracks.length &&
      data.tracks.every((t) => t.at(-1)?.type === 'endOfTrack'),
    'MIDI tronqué ou sans résolution musicale',
  );
  for (const [i, track] of data.tracks.entries()) {
    const label = track.find((e) => e.type === 'trackName')?.text?.trim();
    const matches = names.flatMap((name, j) => (name && name.trim() === label ? [j + 1] : []));
    const part = names.length <= 1 ? 1 : matches.length === 1 ? matches[0] : 0;
    const held = new Map<string, number[]>();
    let at = 0;
    for (const e of track) {
      at += e.deltaTime / div;
      if (e.type !== 'noteOn' && e.type !== 'noteOff') continue;
      const key = e.channel + '/' + e.noteNumber;
      if (e.type === 'noteOn' && e.velocity) {
        if (!held.has(key)) held.set(key, []);
        held.get(key)!.push(at);
      } else {
        const start = held.get(key)?.shift();
        check(start !== undefined, 'Fin de note MIDI isolée');
        hits.push({ part, track: i + 1, channel: e.channel, pitch: e.noteNumber, start, length: at - start });
      }
    }
    check(
      [...held.values()].every((h) => !h.length),
      'MIDI incomplet',
    );
  }
  return hits;
}
export function compareHits(expected: Hit[], got: Hit[], midi: boolean, native = false) {
  const key = (h: Hit) => [h.part ?? 1, h.pitch, ...(native ? [h.staff, h.voice] : [])].join('/');
  const groups = new Map<string, Hit[]>();
  for (const h of got) {
    const k = key(h);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k)!.push(h);
  }
  const order = (x: Hit, y: Hit) => x.start - y.start || x.length - y.length;
  const eps = midi ? 1 / 240 : 1e-5;
  for (const list of groups.values()) list.sort(order);
  const offsets = new Map<string, number>(),
    absentes: Hit[] = [],
    ajouts: Hit[] = [],
    durees: { avant: Hit; apres: Hit }[] = [];
  for (const h of [...expected].sort(order)) {
    const k = key(h),
      list = groups.get(k) ?? [];
    let i = offsets.get(k) ?? 0;
    while (list[i] && list[i].start < h.start - eps) ajouts.push(list[i++]);
    const g = list[i];
    if (!g || !(Math.abs(g.start - h.start) <= eps)) absentes.push(h);
    else {
      i++;
      if (!(Math.abs(g.length - h.length) <= eps)) durees.push({ avant: h, apres: g });
    }
    offsets.set(k, i);
  }
  for (const [k, l] of groups) for (let i = offsets.get(k) ?? 0; i < l.length; i++) ajouts.push(l[i]);
  return {
    attendues: expected.length,
    lues: got.length,
    incertain: got.some((h) => h.part === 0),
    ecarts: Math.max(absentes.length, ajouts.length) + durees.length,
    manquantes: absentes.length,
    ajoutees: ajouts.length,
    dureesModifiees: durees.length,
    premiers: absentes.slice(0, 4),
    premiersAjouts: ajouts.slice(0, 4),
    premieresDurees: durees.slice(0, 4),
  };
}
