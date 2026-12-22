import { clientError, progress } from './guard.js';
import fs from 'node:fs';
import { z } from 'zod';
import { ecrireJson, lireJson } from './files.js';
import {
  compileEditorialProfile,
  transformEditorialScore,
  validateEditorialOverrides,
} from '../service/editorial-score.js';
import { type CompiledEditorialProfile } from '../shared/editorial.js';
import { score, check, parse, xml, credits, kids, one, val, type Score } from './score.js';
import { state, version, local, commit, pages, hash, read } from './workspace.js';
import { add, set, remove } from './edit.js';
import { compare, inspect, savePreviews } from './inspect.js';
export const settings = z.record(z.string(), z.union([z.number(), z.string().max(24)]));
export const styleName = z.string().regex(/^[A-Za-z0-9_-]{1,60}$/);
export const layout = z.strictObject({
  bandeau: z.enum(['colonnes', 'automatique']).optional(),
  parLigne: z.number().int().min(1).max(32).optional(),
  pages: z.number().int().positive().max(150).optional(),
  essais: z.number().int().min(1).max(4).optional(),
  reglages: settings.optional(),
  sauts: z
    .array(
      z.strictObject({
        mesure: z.number().int().positive(),
        type: z.enum(['page', 'line', 'nobreak', 'aucun']),
      }),
    )
    .max(150)
    .optional(),
});
type Layout = z.infer<typeof layout>;
type Style = { profil: CompiledEditorialProfile; preferences: Layout };
const overrides = (o: z.infer<typeof settings> = {}) =>
  validateEditorialOverrides(Object.fromEntries(Object.entries(o).map(([k, v]) => [k, String(v)])));
function path(name: string) {
  return local('Styles', styleName.parse(name) + '.json');
}
function load(name: string) {
  const value = lireJson(path(name)) as Style;
  check(value?.profil, 'Style absent');
  value.preferences = layout.parse(value.preferences);
  parse(value.profil.styleXml);
  return value;
}
export function styles(
  action: string,
  name?: string,
  id?: string,
  base?: string,
  prefs?: Layout,
  v?: number,
) {
  const dir = local('Styles');
  if (action === 'liste')
    return {
      styles: fs.existsSync(dir)
        ? fs
            .readdirSync(dir)
            .filter((n) => n.endsWith('.json'))
            .map((n) => n.slice(0, -5))
        : [],
    };
  check(name, 'Nom requis');
  const file = path(name),
    exists = fs.existsSync(file);
  check(action === 'modifier' ? exists : !exists, 'Style absent ou nom déjà utilisé');
  let value: Style;
  if (action === 'extraire') {
    check(id, 'Partition requise');
    const input = version(state(id), v),
      source = score(input),
      mss = source.entries.get('score_style.mss');
    check(mss, 'Réenregistrer la copie dans MuseScore avec un style MSS');
    const profil = compileEditorialProfile(mss, input, { name });
    value = { profil, preferences: prefs ?? {} };
  } else {
    check(action === 'modifier' || base, 'Indiquez le style de base à copier.');
    const source = load(action === 'modifier' ? name : base!);
    const old = source.profil.summary;
    value = {
      ...source,
      preferences: {
        ...source.preferences,
        ...prefs,
        reglages: { ...source.preferences.reglages, ...prefs?.reglages },
      },
    };
    value.profil.summary = {
      ...old,
      name,
      id: name,
      version: exists ? old.version + 1 : 1,
      predecessorId: old.id,
      createdAt: new Date().toISOString(),
    };
  }
  overrides(value.preferences.reglages);
  if (exists)
    ecrireJson(local('Styles', 'Versions', name + '-' + hash(read(file)) + '.json'), lireJson(file));
  ecrireJson(file, value);
  return {
    nom: name,
    fichier: file,
    version: value.profil.summary.version,
    champs: value.profil.styleFieldNames.length,
    preferences: value.preferences,
  };
}
function breaks(s: Score, params: Layout) {
  const ms = s.measures[0];
  if (!params.parLigne && !params.sauts?.length) return;
  const manual = new Map(params.sauts?.map((x) => [x.mesure, x.type]));
  check(
    manual.size === (params.sauts?.length ?? 0) && [...manual.keys()].every((i) => i <= ms.length),
    'Saut en double ou mesure absente',
  );
  for (const [i, m] of ms.entries()) {
    const explicit = manual.get(i + 1);
    const existing = kids(m, 'LayoutBreak').filter((x) =>
      ['line', 'page', 'nobreak'].includes(val(x, 'subtype')),
    );
    if (!explicit && (!params.parLigne || existing.some((e) => val(e, 'subtype') === 'page'))) continue;
    const type =
      explicit ??
      (i === ms.length - 1 ? 'aucun' : (i + 1) % (params.parLigne ?? 1) === 0 ? 'line' : 'nobreak');
    existing.forEach(remove);
    if (type !== 'aucun') add(add(m, 'LayoutBreak'), 'subtype', type);
  }
}
function geometry(s: Score, changes: Record<string, string>) {
  const data = s.entries.get('score_style.mss');
  check(data, 'Style MSS absent');
  const mss = parse(data),
    style = one(mss, 'Style')!;
  const embedded = one(s.body, 'Style');
  for (const st of embedded ? [style, embedded] : [style]) {
    for (const [key, value] of Object.entries(changes)) set(st, key, value);
    const width = Number(val(st, 'pageWidth') || 8.27),
      use = Number(val(st, 'pagePrintableWidth') || 7);
    for (const side of ['Odd', 'Even'])
      check(
        use + Number(val(st, 'page' + side + 'LeftMargin')) <= width + 0.001,
        'Marge et largeur incompatibles',
      );
  }
  s.entries.set('score_style.mss', Buffer.from(xml(mss)));
}
function header(s: Score) {
  const nodes = kids(s.staves[0]);
  return nodes.slice(0, nodes.indexOf(s.measures[0][0])).filter((n) => n.tagName === 'VBox');
}
function interior(s: Score) {
  return JSON.stringify(
    s.staves.map((st) => {
      let count = 0;
      return kids(st).flatMap((n) => {
        if (n.tagName === 'Measure') count++;
        return count && n.tagName === 'VBox' ? [[count, xml(n)]] : [];
      });
    }),
  );
}
function clearSeparator(s: Score) {
  for (const f of header(s)) {
    const texts = kids(f, 'Text');
    if (
      texts.length === 1 &&
      val(texts[0], 'style') === 'poet' &&
      /^[╎●\s]+$/.test(val(texts[0], 'text')) &&
      kids(f).every((e) => ['height', 'boxAutoSize', 'eid', 'Text'].includes(e.tagName))
    )
      remove(f);
  }
}
function compact(s: Score, style: Style, original: ReturnType<typeof credits>) {
  const { title, composer, subtitle, arranger } = original;
  const mss = parse(s.entries.get('score_style.mss')!),
    source = one(mss, 'Style')!;
  const width = Number(val(source, 'pagePrintableWidth') || 7) * 72;
  if (
    !title ||
    !composer ||
    subtitle ||
    arranger ||
    title.includes('\n') ||
    composer.includes('\n') ||
    !style.profil.headerFramesXml.some((x) => x.includes('___'))
  )
    return false;
  const titlePt = Math.min(32, Math.floor((width * 0.46) / (title.length * 0.66)));
  const creditPt = Math.min(16, Math.floor((width * 0.44) / (composer.length * 0.64)));
  if (titlePt < 19 || creditPt < 10) return false;
  const frames = header(s);
  for (const f of frames) {
    if (
      kids(f).some((e) => !['height', 'boxAutoSize', 'topGap', 'bottomGap', 'Text'].includes(e.tagName)) ||
      kids(f, 'Text').some((t) => !['title', 'subtitle', 'composer', 'poet'].includes(val(t, 'style')))
    )
      return false;
  }
  for (const f of frames) remove(f);
  const frame = add(s.staves[0], 'VBox', undefined, s.measures[0][0]);
  add(frame, 'height', (23 / Number(val(source, 'spatium') || 1.7)).toFixed(4));
  add(frame, 'boxAutoSize', 0);
  add(frame, 'bottomGap', 4);
  const rule = '_'.repeat(Math.floor((width * 0.99) / 6.65));
  for (const [role, prefix, anchor, align, pt, text] of [
    ['subtitle', 'subTitle', 'center', 'center,top', 12, rule],
    ['title', 'title', 'left', 'left,center', titlePt, title],
    ['composer', 'composer', 'right', 'right,center', creditPt, composer],
    ['poet', 'lyricist', 'center', 'center,center', 2, Array(11).fill('●').join('\n')],
    ['subtitle', 'subTitle', 'center', 'center,bottom', 12, rule],
  ] as const) {
    for (const st of [one(s.body, 'Style')!, source]) {
      set(st, prefix + 'FontSize', pt);
      set(st, prefix + 'FontSpatiumDependent', 0);
      set(st, prefix + 'Position', anchor);
      if (role !== 'subtitle') set(st, prefix + 'Align', align);
      const off = set(st, prefix + 'Offset', '');
      off.setAttribute('x', '0');
      off.setAttribute('y', '0');
    }
    const t = add(frame, 'Text');
    add(t, 'style', role);
    add(t, 'text', text);
    add(t, 'size', pt);
    add(t, 'align', align);
    add(t, 'autoplace', 0);
    const off = add(t, 'offset');
    off.setAttribute('x', '0');
    off.setAttribute('y', '0');
  }
  s.entries.set('score_style.mss', Buffer.from(xml(mss)));
  return true;
}
export function candidate(b: Buffer, options: Layout, style?: Style) {
  const changes = overrides(options.reglages);
  let data = b,
    warnings: string[] = [];
  if (style) {
    const c = credits(score(b));
    check(c.title, 'Préciser le titre avant de composer l’en-tête');
    const t = transformEditorialScore(b, '.mscz', style.profil, c, { styleOverrides: changes });
    check(t.comparison.safe, 'Transformation hors cadre éditorial');
    data = t.bytes;
    warnings = t.warnings;
  }
  const s = score(data);
  if (style) {
    clearSeparator(s);
    if (options.bandeau === 'colonnes') {
      if (compact(s, style, credits(score(b))))
        warnings = [
          ...new Set([
            ...warnings,
            'Bandeau en deux colonnes, largeur adaptée. Vérifier les filets et le séparateur.',
          ]),
        ];
      else warnings.push('Bandeau à colonnes impossible, retour au placement automatique.');
    }
  }
  geometry(s, changes);
  breaks(s, options);
  const result = s.pack();
  check(interior(score(b)) === interior(s), 'Titre intermédiaire déplacé ou modifié, mise en page refusée');
  check(compare(b, result).identique, 'Musique modifiée : candidat exclu');
  return { data: result, warnings };
}
export async function arrange(id: string, options: Layout, signal: AbortSignal, name?: string) {
  const s = state(id),
    b = version(s),
    style = name ? load(name) : undefined;
  const params = {
    ...style?.preferences,
    ...options,
    reglages: { ...style?.preferences.reglages, ...options.reglages },
  };
  const attempts = params.essais ?? 3;
  let best:
    | {
        cost: number;
        data: Buffer;
        warnings: string[];
        report: Awaited<ReturnType<typeof inspect>>;
        reglages: Layout['reglages'];
      }
    | undefined;
  const history = [];
  const current = score(b).entries.get('score_style.mss');
  let size =
    Number(
      params.reglages.spatium ??
        (style
          ? val(parse(style.profil.styleXml), 'spatium')
          : current
            ? val(one(parse(current), 'Style')!, 'spatium')
            : null),
    ) || 1.7;
  for (let i = 0; i < attempts; i++) {
    progress('Mise en page, essai ' + (i + 1) + ' sur ' + attempts);
    const reglages = i ? { ...params.reglages, spatium: size } : params.reglages;
    try {
      const { data, warnings } = candidate(b, { ...params, reglages }, style);
      const report = await inspect(data, signal, params.parLigne, params.pages);
      const cost =
        report.problemes.reduce((v, p) => v + (/Bord|Collision/.test(p) ? 50 : 3), 0) +
        (params.pages ? Math.abs(report.pages - params.pages) * 6 : 0);
      history.push({ reglages, cout: cost, problemes: report.problemes });
      if (!best || cost < best.cost) best = { cost, data, warnings, report, reglages };
      if (!cost) break;
      size = Math.min(
        4,
        Math.max(
          0.8,
          Number((size * (params.pages && report.pages < params.pages ? 1.06 : 0.93)).toFixed(3)),
        ),
      );
    } catch (e) {
      signal.throwIfAborted();
      if (!best) throw e;
      history.push({ erreur: clientError(e) });
      break;
    }
  }
  signal.throwIfAborted();
  check(best, 'Aucun candidat acceptable');
  const apercus = savePreviews(id, best.report.apercus);
  return {
    ...commit(s, best.data, name ? 'Style ' + name : 'Mise en page', best.report.pages),
    ...best.report,
    apercus,
    essais: history,
    reglages: best.reglages,
    avertissements: best.warnings,
    musiqueIdentique: true,
  };
}
