import { z } from 'zod';
import { score, check, kids, one, val, xml, credits, type Score, type E } from './score.js';
import { timeline, beats, compareHits } from './music.js';
import { compareEditorialScores } from '../service/editorial-score.js';
import { state, version, commit, pages, convert, read } from './workspace.js';
const pos = z.number().int().positive();
const types = [
  'hauteur',
  'alteration',
  'note',
  'silence',
  'supprimer_note',
  'supprimer_silence',
  'duree',
  'deplacer',
  'liaison',
  'tenue',
  'articulation',
  'ornement',
  'doigte',
  'nuance',
  'soufflet',
  'pedale',
  'tempo',
  'metrique',
  'tonalite',
  'cle',
  'reprise',
  'fin_alternative',
  'barre',
  'texte',
  'paroles',
  'accord',
  'titre',
  'compositeur',
  'arrangeur',
  'copyright',
  'ajouter_mesures',
  'supprimer_mesures',
  'retirer_fin_vide',
  'ajouter_instrument',
  'supprimer_instrument',
  'transposer',
] as const;
export const operation = z.strictObject({
  type: z.enum(types),
  mesure: pos.optional(),
  portee: pos.optional(),
  voix: pos.max(4).optional(),
  temps: z.number().min(1).optional(),
  eid: z.string().min(1).max(128).optional(),
  hauteur: z.number().int().min(0).max(127).optional(),
  tpc: z.number().int().min(-1).max(33).optional(),
  valeur: z.union([z.number(), z.string().max(512)]).optional(),
  fin: pos.optional(),
  tempsFin: z.number().min(1).optional(),
  versVoix: pos.max(4).optional(),
  versPortee: pos.optional(),
  nombre: pos.max(256).optional(),
  note: pos.optional(),
});
type Op = z.infer<typeof operation>;
export function add(p: E, tag: string, text?: string | number, before: E | null = null) {
  const e = p.ownerDocument!.createElement(tag);
  if (text !== undefined) e.textContent = String(text);
  p.insertBefore(e, before);
  return e;
}
export function set(p: E, k: string, v: string | number) {
  const e = one(p, k) ?? add(p, k);
  e.textContent = String(v);
  return e;
}
export function remove(e: E) {
  e.parentNode!.removeChild(e);
}
function unique<T>(xs: T[], msg = 'Cible absente ou ambiguë') {
  check(xs.length === 1, msg);
  return xs[0];
}
function number(v: unknown, min: number, max: number) {
  check(typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max, 'Nombre hors limites');
  return v;
}
function pitch(n: E, p: number | undefined, tpc?: number) {
  const midi = number(p, 0, 127),
    spelling = tpc ?? [14, 21, 16, 11, 18, 13, 20, 15, 10, 17, 12, 19][midi % 12];
  check(
    ((spelling - 14) * 7 - midi) % 12 === 0 && !one(n, 'tpc2') && !one(n, 'fret') && !one(n, 'tie'),
    'Hauteur, tablature ou orthographe incompatible',
  );
  set(n, 'pitch', midi);
  set(n, 'tpc', spelling);
  for (const a of kids(n, 'Accidental')) remove(a);
}
function measure(s: Score, staff?: number, bar?: number) {
  const m = s.measures[(staff ?? 0) - 1]?.[(bar ?? 0) - 1];
  check(m, 'Préciser une portée et une mesure existantes');
  return m;
}
function event(s: Score, o: Op) {
  const events = timeline(s).events;
  check(o.eid || (o.mesure && o.temps), 'Préciser eid ou mesure et temps');
  return unique(
    events.filter(
      (x) =>
        (!o.eid || val(x.e, 'eid') === o.eid || kids(x.e, 'Note').some((n) => val(n, 'eid') === o.eid)) &&
        (!o.mesure || x.bar === o.mesure) &&
        (!o.portee || x.staff === o.portee) &&
        (!o.voix || x.voice === o.voix) &&
        (!o.temps || Math.abs(x.beat - o.temps) < 1e-6),
    ),
  );
}
function note(e: E, o: Op) {
  let ns = kids(e, 'Note');
  if (o.eid && o.eid !== val(e, 'eid')) ns = ns.filter((n) => val(n, 'eid') === o.eid);
  if (o.note) ns = ns.slice(o.note - 1, o.note);
  return unique(ns, 'Note absente ou accord ambigu, préciser note ou eid');
}
function empty(m: E) {
  return kids(m).every(
    (e) =>
      e.tagName === 'eid' ||
      e.tagName === 'LayoutBreak' ||
      (e.tagName === 'voice' &&
        kids(e).every(
          (a) =>
            a.tagName === 'Rest' &&
            val(a, 'durationType') === 'measure' &&
            kids(a).every((x) => ['durationType', 'duration', 'eid'].includes(x.tagName)),
        )),
  );
}
function blank(staff: E, duration: string) {
  const m = add(staff, 'Measure'),
    r = add(add(m, 'voice'), 'Rest');
  add(r, 'durationType', 'measure');
  add(r, 'duration', duration);
  return m;
}
function signature(m: E) {
  let e: E | null = m;
  while (e) {
    if (e.nodeType === 1) {
      const t = e.getElementsByTagName('TimeSig')[0];
      if (t) return val(t, 'sigN') + '/' + val(t, 'sigD');
    }
    e = e.previousSibling as E | null;
  }
  return '4/4';
}
export function partStaves(s: Score, i: number) {
  const defs = kids(s.body, 'Part').map((p) => kids(p, 'Staff')),
    staves = kids(s.body, 'Staff');
  check(defs[i]?.length && defs.flat().length === staves.length, 'Répartition des portées incohérente');
  const offset = defs.slice(0, i).flat().length;
  const group = staves.slice(offset, offset + defs[i].length);
  check(
    group.every(
      (st, k) => !defs[i][k].getAttribute('id') || st.getAttribute('id') === defs[i][k].getAttribute('id'),
    ),
    'Ordre des portées ambigu',
  );
  return group;
}
// Seuls les identifiants de partie stables permettent de détacher une piste sans deviner son instrument.
function preserveMix(s: Score, removed?: E) {
  const raw = s.entries.get('audiosettings.json');
  if (!raw) return;
  const audio = JSON.parse(raw.toString('utf8'));
  const ids = kids(s.body, 'Part').map((p) => p.getAttribute('id'));
  const reason = 'Mixage ambigu. Vérifier les pistes dans MuseScore avant de modifier les instruments.';
  check(audio && Array.isArray(audio.tracks ?? []), reason);
  for (const track of audio.tracks ?? []) {
    const id = String(track?.partId ?? '');
    check(id && ids.filter((v) => v === id).length === 1, reason);
  }
  if (removed && audio.tracks?.length) {
    audio.tracks = audio.tracks.filter(
      (track: { partId: string | number }) => String(track.partId) !== removed.getAttribute('id'),
    );
    s.entries.set('audiosettings.json', Buffer.from(JSON.stringify(audio)));
  }
}
export function dropPart(s: Score, i: number) {
  const parts = kids(s.body, 'Part');
  check(parts.length > 1 && parts[i], 'Instrument manquant ou dernier instrument');
  const group = partStaves(s, i),
    all = kids(s.body, 'Staff');
  const keep = all.filter((st) => !group.includes(st));
  check(keep.length, 'Aucune portée restante');
  if (keep[0] !== all[0]) {
    const anchor = keep[0].firstChild;
    for (const f of kids(all[0], 'VBox')) keep[0].insertBefore(f, anchor);
  }
  for (const st of group) remove(st);
  preserveMix(s, parts[i]);
  remove(parts[i]);
}
function structure(s: Score, o: Op) {
  const ms = s.measures[0],
    count = o.nombre ?? 1;
  check(
    ![...s.entries.keys()].some((k) => k.startsWith('Excerpts/')),
    'Parties liées à détacher avant modification structurelle',
  );
  if (o.type === 'retirer_fin_vide') {
    let index = ms.length;
    while (index > 1 && s.measures.every((a) => empty(a[index - 1]))) index--;
    check(index < ms.length, 'Aucune mesure finale entièrement vide');
    for (const a of s.measures) for (const m of a.slice(index)) remove(m);
  } else if (o.type === 'supprimer_mesures') {
    const start = number(o.mesure, 1, ms.length) - 1;
    check(
      count < ms.length && start + count <= ms.length && !s.body.getElementsByTagName('Spanner').length,
      'Plage impossible ou liaisons à protéger',
    );
    for (const a of s.measures) for (const m of a.slice(start, start + count)) remove(m);
  } else if (o.type === 'ajouter_mesures') {
    const index = number(o.mesure ?? ms.length + 1, 2, ms.length + 1) - 1;
    check(index === ms.length || !s.body.getElementsByTagName('Spanner').length, 'Liaisons à protéger');
    for (const [i, st] of s.staves.entries())
      for (let j = 0; j < count; j++) {
        const m = blank(st, signature(ms[index - 1]));
        if (s.measures[i][index]) st.insertBefore(m, s.measures[i][index]);
      }
  } else if (o.type === 'supprimer_instrument')
    dropPart(s, number(o.valeur, 1, kids(s.body, 'Part').length) - 1);
  else {
    preserveMix(s);
    const catalog: Record<string, [string, string, number]> = {
      flute: ['Flûte', 'wind.flutes.flute', 73],
      violin: ['Violon', 'strings.violin', 40],
      piano: ['Piano', 'keyboard.piano', 0],
      oboe: ['Hautbois', 'wind.reed.oboe', 68],
    };
    const key = String(o.valeur);
    check(
      Object.hasOwn(catalog, key),
      'Instrument pris en charge : flute, violin, oboe ou piano sur une portée',
    );
    const [label, id, program] = catalog[key],
      part = add(s.body, 'Part', undefined, s.staves[0]);
    const staff = add(s.body, 'Staff'),
      nextId = (xs: E[]) => String(1 + Math.max(0, ...xs.map((x) => Number(x.getAttribute('id') || 0))));
    part.setAttribute('id', nextId(kids(s.body, 'Part')));
    staff.setAttribute('id', nextId(s.staves));
    add(part, 'Staff').setAttribute('id', staff.getAttribute('id')!);
    add(part, 'trackName', label);
    const instrument = add(part, 'Instrument');
    instrument.setAttribute('id', key);
    add(instrument, 'longName', label);
    add(instrument, 'trackName', label);
    add(instrument, 'instrumentId', id);
    const channel = add(instrument, 'Channel');
    add(channel, 'program').setAttribute('value', String(program));
    add(channel, 'synti', 'Fluid');
    for (const m of ms) {
      const clone = blank(staff, m.getAttribute('len') || signature(m)),
        v = one(clone, 'voice')!;
      if (m.hasAttribute('len')) clone.setAttribute('len', m.getAttribute('len')!);
      for (const t of ['TimeSig', 'KeySig'])
        for (const x of Array.from(m.getElementsByTagName(t))) {
          const c = x.cloneNode(true) as E;
          kids(c, 'eid').forEach(remove);
          v.insertBefore(c, v.firstChild);
        }
    }
  }
}
function metadata(s: Score, o: Op, text: string) {
  const role = (
      { titre: 'title', compositeur: 'composer', arrangeur: 'arranger', copyright: 'copyright' } as Record<
        string,
        string
      >
    )[o.type],
    name = role === 'title' ? 'workTitle' : role;
  const tags = kids(s.body, 'metaTag').filter((e) => e.getAttribute('name') === name);
  const tag = tags.length ? unique(tags) : add(s.body, 'metaTag', undefined, one(s.body, 'Part')!);
  tag.setAttribute('name', name);
  tag.textContent = text;
  const frames = kids(s.staves[0], 'VBox'),
    texts = frames.flatMap((f) => kids(f, 'Text')).filter((t) => val(t, 'style').toLowerCase() === role);
  if (!texts.length && role === 'copyright') return;
  const frame = frames[0] ?? add(s.staves[0], 'VBox', undefined, s.measures[0][0]);
  const t = texts.length ? unique(texts) : add(frame, 'Text');
  set(t, 'style', role);
  set(t, 'text', text);
}
function spanner(s: Score, o: Op, x: ReturnType<typeof event>) {
  const type = (
    {
      liaison: 'Slur',
      tenue: 'Tie',
      pedale: 'Pedal',
      soufflet: 'HairPin',
      fin_alternative: 'Volta',
    } as Record<string, string>
  )[o.type];
  check(o.fin, 'Mesure de fin requise');
  const y = event(s, { type: o.type, mesure: o.fin, temps: o.tempsFin ?? 1, portee: x.staff, voix: x.voice });
  const bars = y.bar - x.bar,
    delta = y.beat - x.beat;
  check(bars > 0 || (bars === 0 && delta > 0), 'Fin antérieure au départ');
  let a = x.e,
    b = y.e;
  if (type === 'Tie') {
    a = note(x.e, o);
    b = unique(kids(y.e, 'Note').filter((n) => val(n, 'pitch') === val(a, 'pitch')));
    const list = timeline(s).events.filter((e) => e.staff === x.staff && e.voice === x.voice);
    check(
      list.findIndex((t) => t.e === y.e) === list.findIndex((t) => t.e === x.e) + 1,
      'Tenue entre deux notes consécutives uniquement',
    );
  } else if (type === 'Slur') check(a.tagName === 'Chord' && b.tagName === 'Chord', 'Deux accords requis');
  const attach = (e: E, forward: boolean) => {
    const outer = ['Tie', 'Slur'].includes(type)
      ? add(e, 'Spanner')
      : add(e.parentNode as E, 'Spanner', undefined, e);
    outer.setAttribute('type', type);
    if (forward) {
      const inner = add(outer, type);
      if (type === 'Volta') {
        check(x.beat === 1 && y.beat === 1, 'Fins sur barres uniquement');
        const v = number(o.valeur, 1, 9);
        add(inner, 'endHookType', 1);
        add(inner, 'beginText', v);
        add(inner, 'endings', v);
      }
      if (type === 'Pedal') add(inner, 'endHookType', 1);
      if (type === 'HairPin') {
        check(['crescendo', 'diminuendo'].includes(String(o.valeur)), 'Préciser crescendo ou diminuendo');
        add(inner, 'subtype', o.valeur === 'crescendo' ? 0 : 1);
      }
    }
    const loc = add(add(outer, forward ? 'next' : 'prev'), 'location');
    if (bars) add(loc, 'measures', forward ? bars : -bars);
    if (delta) {
      const num = delta * 480;
      check(Number.isInteger(num), 'Position non représentable');
      add(loc, 'fractions', (forward ? num : -num) + '/1920');
    }
  };
  attach(a, true);
  attach(b, false);
}
function rests(parent: E, duration: number, before: E | null = null) {
  check(
    duration >= 0 && Math.abs(duration * 64 - Math.round(duration * 64)) < 1e-6,
    'Découpage de silence impossible',
  );
  for (const [name, value] of Object.entries(beats).sort((a, b) => b[1] - a[1])) {
    while (duration >= value - 1e-8) {
      add(add(parent, 'Rest', undefined, before), 'durationType', name);
      duration -= value;
    }
  }
}
function apply(s: Score, o: Op) {
  const v = o.valeur,
    t = o.type,
    text = typeof v === 'string' ? v : '';
  check(!/[\x00-\x08\x0b-\x1f<>]/.test(text), 'Texte invalide');
  if (
    [
      'ajouter_mesures',
      'supprimer_mesures',
      'retirer_fin_vide',
      'ajouter_instrument',
      'supprimer_instrument',
    ].includes(t)
  )
    return structure(s, o);
  if (['titre', 'compositeur', 'arrangeur', 'copyright'].includes(t)) {
    check(typeof v === 'string', 'Texte requis');
    return metadata(s, o, text);
  }
  if (t === 'transposer') {
    check(
      Object.keys(o).every((k) => k === 'type' || k === 'valeur'),
      'Transposition globale uniquement. Retirer les coordonnées pour transposer tout le morceau.',
    );
    const delta = number(v, -48, 48);
    if (!delta) return;
    check(
      !s.body.getElementsByTagName('Harmony').length &&
        !s.body.getElementsByTagName('transposeChromatic').length,
      'Transposition avec accords chiffrés ou instrument transpositeur non prise en charge',
    );
    for (const st of s.staves) {
      let shift = ((delta * 7 + 606) % 12) - 6;
      for (const node of Array.from(st.getElementsByTagName('*'))) {
        if (node.tagName === 'KeySig' && delta % 12) {
          const k = one(node, 'concertKey') ? 'concertKey' : 'accidental';
          const old = Number(val(node, k));
          check(Number.isInteger(old) && Math.abs(old) <= 7, 'Armure inconnue');
          const dest = ((old + delta * 7 + 606) % 12) - 6;
          shift = dest - old;
          set(node, k, dest);
        }
        if (node.tagName !== 'Note') continue;
        check(
          !one(node, 'tpc2') && !one(node, 'fret') && !one(node, 'tie'),
          'Note transposée, liée ou tablature non prise en charge',
        );
        const midi = number(Number(val(node, 'pitch')) + delta, 0, 127);
        if (delta % 12 === 0) {
          set(node, 'pitch', midi);
          continue;
        }
        let spelling = Number(val(node, 'tpc')) + shift;
        while (spelling > 33) spelling -= 12;
        while (spelling < -1) spelling += 12;
        pitch(node, midi, spelling);
      }
    }
    return;
  }
  if (['metrique', 'tonalite', 'cle', 'barre', 'reprise'].includes(t)) {
    const m = measure(s, o.portee ?? 1, o.mesure);
    if (t === 'reprise') {
      check(['debut', 'fin'].includes(text), 'Début ou fin requis');
      set(
        m,
        text === 'debut' ? 'startRepeat' : 'endRepeat',
        text === 'debut' ? '' : number(o.nombre ?? 2, 2, 16),
      );
      return;
    }
    for (const bar of ['metrique', 'tonalite'].includes(t) ? s.measures.map((a) => a[o.mesure! - 1]) : [m]) {
      const voice = one(bar, 'voice')!;
      const tag = (
        { metrique: 'TimeSig', tonalite: 'KeySig', cle: 'Clef', barre: 'BarLine' } as Record<string, string>
      )[t];
      const found = kids(voice, tag),
        e = found.length ? unique(found) : add(voice, tag, undefined, t === 'barre' ? null : kids(voice)[0]);
      if (t === 'metrique') {
        check(/^([1-9]|[12]\d|3[0-2])\/(1|2|4|8|16|32)$/.test(text), 'Métrique invalide');
        const [n, d] = text.split('/');
        set(e, 'sigN', n);
        set(e, 'sigD', d);
        for (const later of s.measures[s.measures.findIndex((ms) => ms.includes(bar))].slice(o.mesure! - 1)) {
          if (later !== bar && later.getElementsByTagName('TimeSig').length) break;
          for (const r of Array.from(later.getElementsByTagName('Rest')))
            if (val(r, 'durationType') === 'measure') set(r, 'duration', text);
        }
      } else if (t === 'tonalite') set(e, 'concertKey', number(v, -7, 7));
      else if (t === 'cle') {
        check(['G', 'F', 'C3', 'C4'].includes(text), 'Clé invalide');
        set(e, 'concertClefType', text);
        set(e, 'transposingClefType', text);
      } else {
        check(['normal', 'double', 'end', 'dashed', 'dotted'].includes(text), 'Barre invalide');
        set(e, 'subtype', text);
      }
    }
    return;
  }
  const x = event(s, o),
    e = x.e,
    parent = e.parentNode as E;
  if (x.tuplet && (['duree', 'deplacer'].includes(t) || (t === 'supprimer_silence' && text)))
    throw Error('Groupe irrégulier, mesure ' + x.bar + ', temps ' + x.beat);
  if (['liaison', 'tenue', 'pedale', 'soufflet', 'fin_alternative'].includes(t)) return spanner(s, o, x);
  if (t === 'hauteur' || t === 'alteration') {
    const target = note(e, o);
    check(!target.getElementsByTagName('Spanner').length, 'Note liée à protéger');
    check(
      !kids(e, 'Note').some((q) => q !== target && Number(val(q, 'pitch')) === o.hauteur),
      'Hauteur en double dans l’accord',
    );
    if (t === 'alteration') check(o.tpc !== undefined, 'Préciser tpc pour l’orthographe');
    pitch(target, o.hauteur ?? (t === 'alteration' ? Number(val(target, 'pitch')) : undefined), o.tpc);
  } else if (t === 'duree') {
    check(Object.hasOwn(beats, text) && !x.tuplet, 'Durée inconnue ou triolet');
    set(e, 'durationType', text);
    kids(e, 'duration').forEach(remove);
  } else if (t === 'deplacer') {
    const dest = measure(s, o.versPortee ?? x.staff, x.bar),
      idx = o.versVoix ?? x.voice;
    check(
      e.tagName === 'Chord' && !x.tuplet && !e.getElementsByTagName('Spanner').length,
      'Seul un accord sans liaison ni triolet peut être déplacé',
    );
    if (idx === kids(dest, 'voice').length + 1) {
      const complete = timeline(s)
        .events.filter((a) => a.bar === x.bar && a.staff === x.staff && a.voice === x.voice)
        .reduce((sum, a) => sum + a.length, 0);
      const target = add(dest, 'voice');
      rests(target, x.beat - 1);
      target.appendChild(e.cloneNode(true));
      rests(target, complete - x.beat + 1 - x.length);
      rests(parent, x.length, e);
      remove(e);
      return;
    }
    const y = event(s, {
      type: t,
      mesure: x.bar,
      portee: o.versPortee ?? x.staff,
      voix: o.versVoix ?? x.voice,
      temps: x.beat,
    });
    check(!y.tuplet, 'Triolet de destination, mesure ' + y.bar + ', temps ' + y.beat);
    if (y.e.tagName === 'Rest' && y.length > x.length) {
      const vp = y.e.parentNode as E;
      vp.insertBefore(e.cloneNode(true), y.e);
      rests(vp, y.length - x.length, y.e);
      remove(y.e);
      rests(parent, x.length, e);
      remove(e);
      return;
    }
    check(
      y.e.tagName === 'Rest' &&
        x.length === y.length &&
        e !== y.e &&
        !e.getElementsByTagName('Spanner').length,
      'Silence libre de durée identique requis',
    );
    const swap = y.e.cloneNode(true);
    y.e.parentNode!.replaceChild(e.cloneNode(true), y.e);
    parent.replaceChild(swap, e);
  } else if (['note', 'supprimer_silence', 'silence', 'supprimer_note'].includes(t)) {
    check(!e.getElementsByTagName('Spanner').length, 'Liaison à protéger');
    if (t === 'note' || t === 'supprimer_silence') {
      check(t === 'note' || e.tagName === 'Rest', 'Silence requis');
      let chord = e;
      if (e.tagName === 'Rest') {
        chord = add(parent, 'Chord', undefined, e);
        const d =
          text ||
          (val(e, 'durationType') === 'measure'
            ? Object.keys(beats).find((k) => beats[k] === x.length)
            : val(e, 'durationType'));
        check(d && Object.hasOwn(beats, d), 'Préciser la durée dans valeur');
        if (text) {
          check(!x.tuplet && !val(e, 'dots'), 'Silence pointé ou triolet');
          rests(parent, x.length - beats[d], e);
        }
        add(chord, 'durationType', d);
        if (val(e, 'dots')) add(chord, 'dots', val(e, 'dots'));
        remove(e);
      }
      check(!kids(chord, 'Note').some((n) => Number(val(n, 'pitch')) === o.hauteur), 'Note déjà présente');
      pitch(add(chord, 'Note'), o.hauteur, o.tpc);
    } else {
      check(e.tagName === 'Chord', 'Accord requis');
      if (t === 'silence')
        check(
          !o.note && (!o.eid || o.eid === val(e, 'eid')),
          'Silence sur un accord entier uniquement. Pour une seule note, utiliser supprimer_note.',
        );
      if (t === 'supprimer_note' && kids(e, 'Note').length > 1) remove(note(e, o));
      else {
        if (t === 'supprimer_note') note(e, o);
        const r = add(parent, 'Rest', undefined, e);
        add(r, 'durationType', val(e, 'durationType'));
        if (val(e, 'dots')) add(r, 'dots', val(e, 'dots'));
        remove(e);
      }
    }
  } else if (t === 'nuance') {
    check(
      ['pppp', 'ppp', 'pp', 'p', 'mp', 'mf', 'f', 'ff', 'fff', 'ffff', 'sfz', 'fp'].includes(text),
      'Nuance inconnue',
    );
    const previous: E[] = [];
    for (let a = e.previousSibling; a; a = a.previousSibling) {
      if (['Chord', 'Rest'].includes(a.nodeName)) break;
      if (a.nodeName === 'Dynamic') previous.push(a as E);
    }
    const dyn = previous.length ? unique(previous) : add(parent, 'Dynamic', undefined, e);
    set(dyn, 'subtype', text);
    kids(dyn, 'velocity').forEach(remove);
  } else if (t === 'tempo') {
    set(add(parent, 'Tempo', undefined, e), 'tempo', number(v, 10, 400) / 60);
  } else if (t === 'accord') {
    const h = add(parent, 'Harmony', undefined, e);
    set(h, 'root', number(o.tpc, -1, 33));
    set(h, 'name', text);
  } else {
    check(text, 'Texte ou symbole requis');
    if (t === 'texte') set(add(parent, 'StaffText', undefined, e), 'text', text);
    else if (t === 'paroles') {
      check(e.tagName === 'Chord', 'Note requise');
      const lines = kids(e, 'Lyrics');
      set(lines.length ? unique(lines) : add(e, 'Lyrics'), 'text', text);
    } else if (t === 'doigte') set(add(note(e, o), 'Fingering'), 'text', text);
    else {
      check(
        e.tagName === 'Chord' &&
          (t === 'articulation'
            ? ['articStaccatoAbove', 'articTenutoAbove', 'articAccentAbove', 'articMarcatoAbove']
            : ['ornamentTrill', 'ornamentTurn', 'ornamentMordent']
          ).includes(text),
        'Symbole inconnu',
      );
      set(add(e, t === 'ornement' ? 'Ornament' : 'Articulation'), 'subtype', text);
    }
  }
}
export function edit(b: Buffer, ops: Op[]) {
  let s = score(b);
  for (const [i, o] of ops.entries()) {
    try {
      apply(s, o);
      if (
        [
          'ajouter_mesures',
          'supprimer_mesures',
          'ajouter_instrument',
          'supprimer_instrument',
          'retirer_fin_vide',
        ].includes(o.type)
      )
        s = score(s.pack());
    } catch (e) {
      throw Error('Opération ' + (i + 1) + ' : ' + (e as Error).message);
    }
  }
  const { issues } = timeline(s);
  check(!issues.length, issues.slice(0, 4).join(' • '));
  return s.pack();
}
export function verifyAnnotations(source: Score, actual: Score, types: string[]) {
  const labels: Record<string, string> = {
    nuance: 'Dynamic',
    doigte: 'Fingering',
    liaison: 'Slur',
    tenue: 'Tie',
    pedale: 'Pedal',
  };
  function observations(s: Score, tag: string) {
    const t = timeline(s),
      events = new Map(t.events.map((x) => [x.e, x]));
    const found: string[] = [];
    s.measures.forEach((staff, i) =>
      staff.forEach((m, j) =>
        kids(m, 'voice').forEach((v, k) => {
          let beat = 1;
          for (const e of kids(v)) {
            const ev = events.get(e);
            if (ev) beat = ev.beat;
            const key = [i + 1, j + 1, k + 1, beat.toFixed(5)];
            if (tag === 'Dynamic' && e.tagName === tag) found.push([...key, val(e, 'subtype')].join('/'));
            if (tag === 'Fingering')
              for (const n of kids(e, 'Note'))
                for (const f of kids(n, 'Fingering'))
                  found.push([...key, val(n, 'pitch'), val(f, 'text')].join('/'));
            if (['Slur', 'Tie', 'Pedal'].includes(tag)) {
              const spans = e.tagName === 'Spanner' ? [e] : Array.from(e.getElementsByTagName('Spanner'));
              for (const sp of spans)
                if (sp.getAttribute('type') === tag)
                  found.push(
                    [
                      ...key,
                      one(sp, 'next') ? 'début' : 'fin',
                      sp.parentNode?.nodeName === 'Note' ? val(sp.parentNode, 'pitch') : '',
                    ].join('/'),
                  );
            }
            if (ev) beat += ev.length;
          }
        }),
      ),
    );
    return found.sort();
  }
  const controles = [...new Set(types.filter((t) => Object.hasOwn(labels, t)))];
  for (const type of controles) {
    const wanted = observations(source, labels[type]),
      got = observations(actual, labels[type]);
    check(
      wanted.length && JSON.stringify(wanted) === JSON.stringify(got),
      'Annotation non retrouvée à la relecture, ' + type,
    );
  }
  return { controles, aRelire: [...new Set(types.filter((t) => !Object.hasOwn(labels, t)))] };
}
export async function modify(id: string, ops: Op[], signal: AbortSignal, expectedVersion?: number) {
  const s = state(id);
  check(!expectedVersion || expectedVersion === s.versions.length, 'Version dépassée');
  const old = version(s),
    b = edit(old, ops);
  const roundtrip = score(read((await convert(b, 'mscz', signal)).out)),
    expected = score(b);
  check(
    roundtrip.measures[0].length === expected.measures[0].length &&
      roundtrip.staves.length === expected.staves.length,
    'MuseScore a changé la structure des portées',
  );
  const played = timeline(roundtrip),
    intended = timeline(expected);
  const diff = compareHits(intended.hits, played.hits, false, true);
  const first = diff.premiers[0] ?? diff.premiersAjouts[0] ?? diff.premieresDurees[0]?.avant;
  check(
    !played.issues.length && !diff.ecarts,
    'Relecture différente, portée ' + first?.staff + ', voix ' + first?.voice + ', position ' + first?.start,
  );
  const annotations = verifyAnnotations(
    expected,
    roundtrip,
    ops.map((o) => o.type),
  );
  const files = await pages(b, signal);
  signal.throwIfAborted();
  return { ...commit(s, b, ops.map((o) => o.type).join(', '), files.length), annotations };
}
