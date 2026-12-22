import { type Score, one, kids, val, check } from './score.js';
import { timeline, type Hit } from './music.js';
// Chronologie bornée. Un renvoi non compris rend la comparaison indéterminée.
export function playback(s: Score) {
  const t = timeline(s),
    ms = s.measures[0];
  const fallback = (raison: string) => ({ hits: t.hits, ordre: ms.map((_, i) => i), secondes: null, raison });
  if (
    t.issues.length ||
    ['Jump', 'MeasureRepeat', 'Fermata', 'GradualTempoChange'].some(
      (n) => s.body.getElementsByTagName(n).length,
    )
  )
    return fallback('Renvoi, point d’orgue, variation de tempo ou durée à relire');
  const endings = new Map<number, number[]>(),
    ordre: number[] = [];
  let begin = 0,
    pass = 1,
    open = false;
  for (const [i, m] of ms.entries()) {
    for (const e of Array.from(m.getElementsByTagName('Spanner'))) {
      const v = one(e, 'Volta');
      if (!v) continue;
      const n = Number(e.getElementsByTagName('measures')[0]?.textContent);
      const runs = val(v, 'endings').split(',').map(Number);
      if (
        !Number.isInteger(n) ||
        n < 1 ||
        n + i > ms.length ||
        runs.some((x) => !Number.isInteger(x) || x < 1 || x > 16)
      )
        return fallback('Fins alternatives complexes');
      for (let j = i; j < i + n; j++) {
        if (endings.has(j)) return fallback('Fins superposées');
        endings.set(j, runs);
      }
    }
  }
  const byBar = t.bars.map(() => [] as Hit[]);
  let at = 0;
  for (const h of [...t.hits].sort((a, b) => a.start - b.start)) {
    while (t.bars[at + 1] && h.start >= t.bars[at + 1].start - 1e-6) at++;
    byBar[at].push(h);
  }
  let total = 0,
    bps = 2,
    seconds = 0;
  const hits: Hit[] = [];
  for (let i = 0, steps = 0; i < ms.length;) {
    if (++steps > 16 * ms.length || hits.length > 1000000) return fallback('Reprises trop complexes');
    const m = ms[i];
    if (one(m, 'startRepeat') && !(open && begin === i)) {
      if (open) return fallback('Reprises imbriquées');
      open = true;
      begin = i;
      pass = 1;
    }
    if (!endings.has(i) || endings.get(i)!.includes(pass)) {
      ordre.push(i);
      const bar = t.bars[i];
      for (const h of byBar[i]) hits.push({ ...h, start: total + h.start - bar.start });
      const tempos = Array.from(m.getElementsByTagName('Tempo'));
      let last = 0;
      for (const tempo of tempos) {
        const speed = Number(val(tempo, 'tempo'));
        const voice = tempo.parentNode!;
        if (voice.nodeName !== 'voice' || !Number.isFinite(speed) || speed <= 0)
          return fallback('Tempo incomplet');
        const anchor = t.events.find(
          (a) =>
            a.bar === i + 1 &&
            a.staff === 1 &&
            a.e.parentNode === voice &&
            kids(voice).indexOf(a.e) > kids(voice).indexOf(tempo),
        );
        if (!anchor || anchor.beat - 1 < last) return fallback('Position de tempo indéterminée');
        seconds += (anchor.beat - 1 - last) / bps;
        last = anchor.beat - 1;
        bps = speed;
      }
      seconds += (bar.length - last) / bps;
      total += bar.length;
    }
    if (one(m, 'endRepeat')) {
      const n = Number(val(m, 'endRepeat') || 2);
      if (!Number.isInteger(n) || n < 2 || n > 16) return fallback('Nombre de reprises inconnu');
      if (pass < n) {
        open = true;
        pass++;
        i = begin;
        continue;
      }
      open = false;
      begin = i + 1;
    }
    i++;
  }
  if (open) return fallback('Reprise incomplète');
  return { hits, ordre, secondes: seconds, raison: undefined };
}
export function eventTimes(elements: ReturnType<typeof kids>) {
  const values: number[] = [];
  for (const e of elements) {
    const attr = e.getAttribute('position'),
      n = Number(attr);
    check(
      attr?.trim() && Number.isFinite(n) && n >= 0 && n >= (values.at(-1) ?? 0),
      'Chronologie de lecture incomplète',
    );
    values.push(n);
  }
  check(values.length, 'Aucun repère de lecture');
  return values.map((v) => v / 1000);
}
