import { randomUUID } from 'node:crypto';
import { deflateRawSync } from 'node:zlib';
import { DOMParser, XMLSerializer, type Document, type Element, type Node } from '@xmldom/xmldom';
import { scoreCrc32, scoreXmlRoot, unzipScoreArchive } from './score-input.js';
import { EDITORIAL_STYLE_OVERRIDES, type CompiledEditorialProfile, type EditorialComparison, type EditorialDifference, type EditorialHeaderLayout, type ScoreCredits } from '../shared/editorial.js';

export const EDITORIAL_RULE_VERSION = 'editorial-1.1.0';
const utf8 = new TextDecoder('utf-8', { fatal: true });
const MAX_BYTES = 50 * 1024 * 1024;
const META_NAMES = new Set(['workTitle', 'subtitle', 'composer', 'arranger', 'copyright']);
const META_CREDITS: Record<string, keyof ScoreCredits> = { workTitle: 'title', subtitle: 'subtitle', composer: 'composer', arranger: 'arranger', copyright: 'copyright' };
const SEMANTIC_STYLE = /^(?:concertPitch|swing.*|play.*|gateTime.*|articulation.*GateTime|useDefaultArticulations|chordDescriptionFile|chordStyle|chordSymbolSpelling|capoPosition|createMultiMeasureRestsPlayback|.*(?:Text|ContText))$/;
const FRAME_GEOMETRY = new Set(['height', 'width', 'boxAutoSize', 'topGap', 'bottomGap', 'leftMargin', 'rightMargin', 'topMargin', 'bottomMargin', 'offset', 'minDistance', 'autoplace', 'visible', 'color', 'spatium']);
const TEXT_GEOMETRY = new Set(['style', 'size', 'offset', 'fontFace', 'fontSize', 'fontStyle', 'align', 'position', 'color', 'visible', 'autoplace', 'minDistance', 'frameType', 'framePadding', 'frameWidth', 'frameRound', 'frameFgColor', 'frameBgColor', 'z']);
const ROLES = new Set(['title', 'subtitle', 'composer', 'poet', 'lyricist', 'arranger', 'copyright']);
const REPLACED_SOURCE_ROLES = new Set(['title', 'subtitle', 'composer', 'arranger', 'copyright']);
const KNOWN = new Set((`museScore programVersion programRevision Score eid Division showInvisible showUnprintable showFrames showMargins open metaTag Order name instrument family section unsorted Part Staff StaffType type lines lineDistance yoffset clef barlines slashStyle showBarlines showLedgerLines stemless genClef genTimesig genKeysig invisible small Instrument longName shortName trackName instrumentId Channel controller program bank synti midiChannel midiPort transposeDiatonic transposeChromatic partId instrumentName templateId stringData fret strings string useDrumset Drum pitch head line voice stem invalid tick Fraction numerator denominator VBox HBox TBox FBox Text style text height width boxAutoSize topGap bottomGap leftMargin rightMargin topMargin bottomMargin size Measure len no irregular stretched nominal sigN sigD userStretch breakMultiMeasureRest noOffset systemInitialBarline barLineSpan barLineSpanFrom barLineSpanTo playbackVoice stemDirection voice Chord Rest durationType duration dots durationTicks Beam BeamMode noStem Note pitch tpc tpc2 accidental Accidental subtype bracket role small ghost dead head headGroup headType mirror userMirror dotPosition play events Event ontime len velo velocity velocityType tuning FretDiagram StaffText SystemText RehearsalMark Dynamic dynType velocityChange dynRange Tempo tempo followText fermata Articulation anchor direction Ornament articulation textType KeySig accidental cancel custom atonal TimeSig sigN sigD stretchN stretchD groups showCourtesySig showCourtesy Clef concertClefType transposingClefType clefType Tuplet normalNotes actualNotes baseNote Number numberType bracketType up isSmall p1 p2 l1 l2 r1 r2 Spanner type next prev location measures fractions staves voices notes Slur Tie HairPin Hairpin Pedal Ottava Volta TextLine Glissando Trill Vibrato PalmMute LetRing GradualTempoChange beginText continueText endText endHookType beginHookType numbers endings beginFontFace beginFontSize endFontFace endFontSize lineStyle lineWidth dashLineLen dashGapLen circledTip veloChange singleNoteDynamics useTextLine useSymbols method beginTextAlign endTextAlign beginTextOffset endTextOffset Segments Segment offset off2 autoplace minDistance visible color z linkToPrevious linkToNext linked linkedMain id Link main linked main linkedMain location BarLine barLineType span spanFrom spanTo LayoutBreak subtype pause startWithLongNames startWithMeasureOne firstSystemIndentation lastSystemFillLimit Lyrics syllabic ticks verse placement Harmony root rootCase base extension name playLeft symbol symbolRepeat isInBracket FretDiagram fingering Fingering StringData StringNumber StaffState InstrumentChange InstrumentExcerpt Excerpt parts trackMapping title layoutMode pageNumberOffset MultiMeasureRest EndBarLine Marker Jump label jumpTo playUntil continueAt playRepeats RepeatMeasure startRepeat endRepeat repeatCount repeatJump systemLock KeySym Sym symbol pos sym seg QPointF Point point curve lasso measureNumberMode MeasureNumber no mmRestRange bracket spanWidth systemHeader x y xoffset yoffset leadingSpace trailingSpace stretch userStretch durationType beamMode stemDirection Stem Hook LedgerLine Box Image path imagePath autoScale aspectRatio sizeIsSpatium parent XML html body b i u s sub sup font br sym a score lyricsPart vocalStaff defaultClef defaultClefType brackets barlineSpan staffType genDurations name visibleOpenStrings drawStaticFretDiagram gridUsed divisions excerptIndex initialPartId playbackChannel name instrumentId`.split(/\s+/)));
const LIMITATIONS = [
  'Comparaison de l’identité XML ordonnée hors style global, cinq métadonnées et bandeau initial explicitement déclarés ; aucune interprétation acoustique.',
  'L’identité des éléments inconnus est conservée et vérifiée ; leur signification musicale n’est pas interprétée et reste à vérifier.',
  'Polices réellement disponibles, collisions, débordements, pagination et tournages de page nécessitent les exports et la revue visuelle.',
  'Le bandeau conserve les polices et deux filets du modèle : deux colonnes avec séparateur décoratif pour des crédits courts, zones empilées pour les textes longs, sous-titres ou arrangeurs ; les offsets d’exemple sont réinitialisés.',
];

function fail(message: string): never { throw new Error(`Préparation éditoriale refusée : ${message}`); }
function elements(parent: Node): Element[] { return Array.from(parent.childNodes ?? []).filter(node => node.nodeType === 1) as Element[]; }
function direct(parent: Node, name: string): Element | undefined { return elements(parent).find(child => child.tagName === name); }
function xml(node: Node): string { return new XMLSerializer().serializeToString(node); }
function parse(bytes: Buffer, expected = 'museScore'): Document {
  if (!bytes.length || bytes.length > MAX_BYTES) fail('XML vide ou supérieur à 50 Mo.');
  if (scoreXmlRoot(bytes) !== expected) fail(`racine XML attendue : ${expected}.`);
  let text: string;
  try { text = utf8.decode(bytes); } catch { fail('XML non UTF-8.'); }
  const document = new DOMParser({ onError: (level, message) => { fail(`XML invalide (${level}) : ${message.slice(0, 180)}`); } }).parseFromString(text!, 'application/xml');
  if (!document.documentElement! || document.documentElement!.tagName !== expected) fail('document XML invalide.');
  return document;
}
function parseFragment(source: string, expected: string): Element {
  const doc = parse(Buffer.from(`<museScore>${source}</museScore>`));
  const list = elements(doc.documentElement!);
  if (list.length !== 1 || list[0]!.tagName !== expected) fail(`fragment ${expected} invalide.`);
  return list[0]!;
}
interface ScoreDocument { document: Document; entries: Map<string, Buffer>; mainName: string; zipped: boolean }
function readNative(bytes: Buffer, extension: string): ScoreDocument {
  if (!Buffer.isBuffer(bytes) || !bytes.length || bytes.length > MAX_BYTES) fail('partition vide ou supérieure à 50 Mo.');
  const normalized = extension.toLowerCase();
  if (!['.mscx', '.mscz'].includes(normalized)) fail('une partition MuseScore native est requise ; importer et vérifier le MusicXML dans MuseScore au préalable.');
  const entries = normalized === '.mscz' ? unzipScoreArchive(bytes) : new Map<string, Buffer>([['score.mscx', bytes]]);
  const names = [...entries.keys()].filter(name => /\.mscx$/i.test(name));
  if (names.length !== 1) fail('une seule partition principale MSCX est requise.');
  for (const [name, content] of entries) if (/\.(?:xml|mscx|mss)$/i.test(name)) scoreXmlRoot(content);
  const mainName = names[0]!, document = parse(entries.get(mainName)!);
  const scores = elements(document.documentElement!).filter(child => child.tagName === 'Score');
  if (scores.length !== 1) fail('un seul Score racine est requis.');
  if (!/^4\.(?:[0-9]+)$/.test(document.documentElement!.getAttribute('version') ?? '')) fail('seul le format natif MuseScore 4 est pris en charge.');
  return { document, entries, mainName, zipped: normalized === '.mscz' };
}
function scoreOf(document: Document): Element { return direct(document.documentElement!, 'Score')!; }
function firstStaff(document: Document): Element {
  const staff = elements(scoreOf(document)).find(child => child.tagName === 'Staff' && direct(child, 'Measure'));
  if (!staff) fail('aucune portée musicale contenant des mesures.');
  return staff!;
}
function leadingFrames(staff: Element): Element[] {
  const result: Element[] = [];
  for (const child of elements(staff)) {
    if (child.tagName === 'Measure') break;
    if (child.tagName === 'VBox') result.push(child);
  }
  return result;
}
function removeChildren(node: Node): void { while (node.firstChild) node.removeChild(node.firstChild); }
function textSet(element: Element, text: string): void { removeChildren(element); element.appendChild(element.ownerDocument!.createTextNode(text)); }
function childSet(parent: Element, name: string, text: string): Element {
  let child = direct(parent, name);
  if (!child) { child = parent.ownerDocument!.createElement(name); parent.appendChild(child); }
  textSet(child!, text); return child!;
}
function cleanString(value: unknown, label: string, max: number, required = false): string {
  if (typeof value !== 'string' || value.length > max || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]/.test(value)) fail(`${label} invalide ou trop long.`);
  for (const point of value) { const code = point.codePointAt(0)!; if (code >= 0xd800 && code <= 0xdfff) fail(`${label} contient une séquence Unicode invalide.`); }
  const normalized = value.replace(/\r\n?/g, '\n').trim();
  if (required && !normalized) fail(`${label} est requis.`);
  return normalized;
}
export function validateScoreCredits(credits: ScoreCredits): ScoreCredits {
  if (!credits || typeof credits !== 'object' || Array.isArray(credits) || Object.keys(credits).some(key => !['title', 'subtitle', 'composer', 'arranger', 'copyright'].includes(key))) fail('les crédits doivent contenir uniquement les cinq rôles éditoriaux.');
  return { title: cleanString(credits.title, 'Titre', 500, true), subtitle: cleanString(credits.subtitle, 'Sous-titre', 1000), composer: cleanString(credits.composer, 'Compositeur', 1000), arranger: cleanString(credits.arranger, 'Arrangeur', 1000), copyright: cleanString(credits.copyright, 'Copyright', 2000) };
}
function roleOf(text: Element): string { return direct(text, 'style')?.textContent?.trim().toLowerCase() ?? ''; }
function decorativeText(text: Element): boolean {
  const content = direct(text, 'text');
  if (!content || !/^[\s_─━—–\-·•●○]+$/.test(content.textContent ?? '')) return false;
  return [...walk(content)].every(node => ['text', 'br', 'font'].includes(node.tagName));
}
function editorialText(element: Element): boolean {
  return element.tagName === 'Text' && (REPLACED_SOURCE_ROLES.has(roleOf(element)) || decorativeText(element))
    && elements(element).every(child => child.tagName === 'text' || child.tagName === 'eid' || (TEXT_GEOMETRY.has(child.tagName) && !elements(child).length));
}
function previewEntry(name: string): boolean { return name === 'Thumbnails/thumbnail.png'; }
function *walk(parent: Element): Generator<Element> { yield parent; for (const child of elements(parent)) yield* walk(child); }
function cleanGeometry(source: Element, allowed: Set<string>, document: Document): Element {
  const target = document.createElement(source.tagName);
  for (const child of elements(source)) if (allowed.has(child.tagName)) {
    // Geometry is copied structurally, never arbitrary nested score or textual payload.
    if (elements(child).length || (child.textContent ?? '').length > 300) continue;
    target.appendChild(document.importNode(child, true));
  }
  return target;
}
function makeText(document: Document, role: string, content: string): Element {
  const element = document.createElement('Text'); childSet(element, 'style', role); childSet(element, 'text', content); return element;
}
function cleanProfileStyle(style: Element): { element: Element; removedTextFields: string[] } {
  const copy = style.cloneNode(true) as Element;
  const removedTextFields: string[] = [];
  const names = new Set<string>();
  for (const field of elements(copy)) {
    if (names.has(field.tagName)) fail(`champ de style dupliqué : ${field.tagName}.`);
    names.add(field.tagName);
    if (/^(?:even|odd)(?:Header|Footer)[LCR]$/.test(field.tagName)) {
      // Known dynamic macros are retained. Any literal example author/title is removed.
      const value = field.textContent ?? '';
      if (!/^(?:\s|\$[CPNn]|\$:?(?:workTitle|subtitle|composer|arranger|copyright):?)*$/.test(value)) { textSet(field, ''); removedTextFields.push(field.tagName); }
    }
    if (SEMANTIC_STYLE.test(field.tagName)) copy.removeChild(field);
  }
  // Always retain a dynamic copyright, without copying any title or author literal.
  if (!(direct(copy, 'evenFooterC')?.textContent ?? '').includes('$C')) childSet(copy, 'evenFooterC', '$C\n$N');
  if (!(direct(copy, 'oddFooterC')?.textContent ?? '').includes('$C')) childSet(copy, 'oddFooterC', '$C\n$N');
  return { element: copy, removedTextFields };
}

export interface CompileEditorialProfileOptions { id?: string; name: string; version?: number; predecessorId?: string | null; createdAt?: string; notes?: string; availableFonts?: string[] }
export function compileEditorialProfile(styleBytes: Buffer, templateBytes: Buffer, options: CompileEditorialProfileOptions): CompiledEditorialProfile {
  const name = cleanString(options?.name, 'Nom du profil', 160, true), notes = cleanString(options.notes ?? '', 'Notes du profil', 4000);
  const version = options.version ?? 1;
  if (!Number.isSafeInteger(version) || version < 1 || version > 1000000) fail('version de profil invalide.');
  const id = options.id ?? randomUUID(), createdAt = options.createdAt ?? new Date().toISOString();
  if (!/^[\w-]{1,100}$/.test(id) || !Number.isFinite(Date.parse(createdAt))) fail('identifiant ou date de profil invalide.');
  const styleDocument = parse(styleBytes), style = direct(styleDocument.documentElement!, 'Style');
  if (!style || elements(styleDocument.documentElement!).length !== 1 || !elements(style).length) fail('un fichier MSS avec un unique Style est requis.');
  const sanitized = cleanProfileStyle(style!);
  const template = readNative(templateBytes, templateBytes.readUInt32LE(0) === 0x04034b50 ? '.mscz' : '.mscx');
  const sourceFrames = leadingFrames(firstStaff(template.document));
  const headerDocument = parse(Buffer.from('<museScore/>'));
  const frames: Element[] = [];
  const limitations = [...LIMITATIONS];
  for (const source of sourceFrames) {
    const frame = cleanGeometry(source, FRAME_GEOMETRY, headerDocument);
    for (const object of elements(source).filter(child => child.tagName === 'Text')) {
      const role = roleOf(object), decoration = decorativeText(object);
      if (!ROLES.has(role) && !decoration) { limitations.push('Un texte non éditorial du bandeau modèle a été omis ; il ne devient pas une règle.'); continue; }
      const cleaned = cleanGeometry(object, TEXT_GEOMETRY, headerDocument);
      if (decoration) cleaned.appendChild(headerDocument.importNode(direct(object, 'text')!, true));
      else {
        const placeholder = role === 'title' ? '{{title}}' : role === 'subtitle' ? '{{subtitle}}' : role === 'composer' ? '{{composerAndArranger}}' : role === 'copyright' ? '{{copyright}}' : '{{arranger}}';
        childSet(cleaned, 'text', placeholder);
      }
      frame.appendChild(cleaned);
    }
    if (elements(source).some(child => !FRAME_GEOMETRY.has(child.tagName) && !['Text', 'eid'].includes(child.tagName))) limitations.push('Des objets du bandeau modèle hors géométrie et texte approuvés ont été omis.');
    frames.push(frame);
  }
  if (!frames.length) { const frame = headerDocument.createElement('VBox'); childSet(frame, 'height', '12'); frames.push(frame); limitations.push('Le modèle ne contenait pas de bandeau initial : un cadre de texte minimal est utilisé.'); }
  const all = frames.flatMap(frame => elements(frame).filter(child => child.tagName === 'Text'));
  if (!all.some(text => direct(text, 'text')?.textContent === '{{title}}')) frames[0]!.appendChild(makeText(headerDocument, 'title', '{{title}}'));
  if (!all.some(text => direct(text, 'text')?.textContent === '{{composerAndArranger}}')) frames[0]!.appendChild(makeText(headerDocument, 'composer', '{{composerAndArranger}}'));
  // A decorative subtitle cannot receive the semantic subtitle; keep the decoration and add a separate object.
  if (!all.some(text => direct(text, 'text')?.textContent === '{{subtitle}}')) frames[0]!.appendChild(makeText(headerDocument, 'subtitle', '{{subtitle}}'));
  if (sanitized.removedTextFields.length) limitations.push(`Textes fixes de pied/en-tête retirés : ${sanitized.removedTextFields.join(', ')}.`);
  const styleFieldNames = elements(sanitized.element).map(field => field.tagName);
  const fontNames = [...new Set(elements(sanitized.element).filter(field => /(?:FontFace|FontFamily)$|^(?:musicalSymbolFont|musicalTextFont|dynamicsFont)$/.test(field.tagName)).map(field => field.textContent?.trim() ?? '').filter(Boolean))].sort();
  if (options.availableFonts) for (const font of fontNames) if (!options.availableFonts.some(value => value.toLocaleLowerCase() === font.toLocaleLowerCase())) limitations.push(`Police déclarée indisponible : ${font}.`);
  return { summary: { id, name, version, predecessorId: options.predecessorId ?? null, createdAt, ruleVersion: EDITORIAL_RULE_VERSION, styleFieldCount: styleFieldNames.length, fontNames, limitations: [...new Set(limitations)], notes }, styleXml: xml(sanitized.element), headerFramesXml: frames.map(xml), styleFieldNames };
}

export function validateEditorialOverrides(input: Record<string, string> = {}): Record<string, string> {
  if (!input || typeof input !== 'object' || Array.isArray(input) || Object.keys(input).length > Object.keys(EDITORIAL_STYLE_OVERRIDES).length) fail('exceptions de style invalides.');
  const result: Record<string, string> = {};
  for (const [name, value] of Object.entries(input)) {
    const rule = Object.hasOwn(EDITORIAL_STYLE_OVERRIDES, name) ? EDITORIAL_STYLE_OVERRIDES[name] : null;
    if (!rule || typeof value !== 'string' || !/^(?:\d+(?:\.\d+)?|\.\d+)$/.test(value) || value.length > 24 || !Number.isFinite(Number(value)) || Number(value) < rule.min || Number(value) > rule.max) fail(`exception de style interdite ou hors limites : ${name}.`);
    result[name] = value;
  }
  return result;
}

/** Rebuilds a bounded ZIP in memory. No archive paths are ever extracted or executed. */
export function writeScoreArchive(entries: Map<string, Buffer>): Buffer {
  if (!entries.size || entries.size > 1000) fail('nombre d’entrées ZIP invalide.');
  const locals: Buffer[] = [], directory: Buffer[] = []; let offset = 0, expanded = 0;
  for (const [name, content] of entries) {
    const filename = Buffer.from(name), compressed = deflateRawSync(content), checksum = scoreCrc32(content);
    if (!filename.length || filename.length > 65535 || name.includes('\\') || name.startsWith('/') || name.includes(':') || name.includes('\0') || name.split('/').some(part => part === '..' || part === '.')) fail('chemin ZIP interdit.');
    expanded += content.length;
    if (expanded > 64 * 1024 * 1024) fail('archive décompressée supérieure à 64 Mo.');
    const local = Buffer.alloc(30); local.writeUInt32LE(0x04034b50); local.writeUInt16LE(20, 4); local.writeUInt16LE(0x800, 6); local.writeUInt16LE(8, 8); local.writeUInt32LE(checksum, 14); local.writeUInt32LE(compressed.length, 18); local.writeUInt32LE(content.length, 22); local.writeUInt16LE(filename.length, 26);
    const central = Buffer.alloc(46); central.writeUInt32LE(0x02014b50); central.writeUInt16LE(20, 4); central.writeUInt16LE(20, 6); central.writeUInt16LE(0x800, 8); central.writeUInt16LE(8, 10); central.writeUInt32LE(checksum, 16); central.writeUInt32LE(compressed.length, 20); central.writeUInt32LE(content.length, 24); central.writeUInt16LE(filename.length, 28); central.writeUInt32LE(offset, 42);
    locals.push(local, filename, compressed); directory.push(central, filename); offset += local.length + filename.length + compressed.length;
  }
  const centralBytes = Buffer.concat(directory), end = Buffer.alloc(22); end.writeUInt32LE(0x06054b50); end.writeUInt16LE(entries.size, 8); end.writeUInt16LE(entries.size, 10); end.writeUInt32LE(centralBytes.length, 12); end.writeUInt32LE(offset, 16);
  const bytes = Buffer.concat([...locals, centralBytes, end]); if (bytes.length > MAX_BYTES) fail('archive finale supérieure à 50 Mo.');
  unzipScoreArchive(bytes); return bytes;
}

interface Projection { value: string; path: string }
function project(input: ScoreDocument, allowEditorial: boolean): Projection[] {
  const document = input.document;
  const output: Projection[] = [], score = scoreOf(document), first = firstStaff(document), frames = new Set(leadingFrames(first));
  if (allowEditorial) {
    const embedded = direct(score, 'Style'), external = input.entries.has('score_style.mss') ? direct(parse(input.entries.get('score_style.mss')!).documentElement!, 'Style') : undefined;
    const style = embedded ?? external;
    const protectedFields = style ? elements(style).filter(field => SEMANTIC_STYLE.test(field.tagName)) : [];
    if (protectedFields.length) output.push({ path: '/museScore/Score/protectedStyle', value: `protectedStyle:${protectedFields.map(xml).join('')}` });
    if (embedded && external) {
      const a = elements(embedded).filter(field => SEMANTIC_STYLE.test(field.tagName)).map(xml).join('');
      const b = elements(external).filter(field => SEMANTIC_STYLE.test(field.tagName)).map(xml).join('');
      if (a !== b) output.push({ path: '/museScore/Score/protectedStyleConflict', value: `protectedStyleConflict:${a}:${b}` });
    }
  }
  function visit(node: Node, path: string, preserveWhitespace = false): void {
    if (node.nodeType === 3 || node.nodeType === 4) { const content = node.nodeValue ?? ''; if (content.trim() || preserveWhitespace) output.push({ path, value: `text:${content}` }); return; }
    if (node.nodeType === 8) { output.push({ path, value: `comment:${node.nodeValue}` }); return; }
    if (node.nodeType === 7) { output.push({ path, value: `pi:${node.nodeName}:${node.nodeValue}` }); return; }
    if (node.nodeType !== 1) return;
    const element = node as Element;
    if (allowEditorial && element.parentNode === score && element.tagName === 'Style') {
      // Source playback/harmony semantics embedded in Style are not an editorial scope.
      return;
    }
    if (allowEditorial && element.parentNode === score && element.tagName === 'metaTag' && META_NAMES.has(element.getAttribute('name') ?? '')) return;
    if (allowEditorial && frames.has(element)) {
      // Only explicit editorial text and frame geometry disappear. Unknown objects and content remain compared.
      const retained = elements(element).filter(child => !FRAME_GEOMETRY.has(child.tagName) && child.tagName !== 'eid' && !editorialText(child));
      if (retained.length) for (const [index, child] of retained.entries()) visit(child, `${path}/retained[${index + 1}]`);
      return;
    }
    const attrs = Array.from(element.attributes).map(attr => [attr.name, attr.value]).sort((a, b) => a[0]!.localeCompare(b[0]!));
    output.push({ path, value: `start:${element.tagName}:${JSON.stringify(attrs)}` });
    const positions = new Map<string, number>();
    for (const child of Array.from(element.childNodes)) {
      const name = child.nodeType === 1 ? child.nodeName : child.nodeType === 8 ? '#comment' : child.nodeType === 7 ? '#pi' : '#text';
      const index = (positions.get(name) ?? 0) + 1; positions.set(name, index);
      visit(child, `${path}/${name}[${index}]`, preserveWhitespace || element.tagName === 'text');
    }
    output.push({ path, value: `end:${element.tagName}` });
  }
  for (const child of Array.from(document.childNodes)) {
    if (child.nodeType === 7 && child.nodeName.toLowerCase() === 'xml') continue;
    visit(child, child === document.documentElement ? '/museScore' : `/${child.nodeName}`);
  }
  return output;
}

export function compareEditorialScores(beforeBytes: Buffer, beforeExtension: string, afterBytes: Buffer, afterExtension: string, options: { allowEditorialChanges?: boolean } = {}): EditorialComparison {
  const before = readNative(beforeBytes, beforeExtension), after = readNative(afterBytes, afterExtension), allow = options.allowEditorialChanges === true;
  const left = project(before, allow), right = project(after, allow), differences: EditorialDifference[] = [];
  let differenceCount = 0;
  const push = (difference: EditorialDifference): void => { differenceCount++; if (differences.length < 100) differences.push(difference); };
  for (let index = 0; index < Math.max(left.length, right.length); index++) {
    const a = left[index], b = right[index];
    if (a?.value !== b?.value) push({ path: b?.path ?? a!.path, kind: !a ? 'added' : !b ? 'removed' : 'changed', before: a?.value.slice(0, 1000) ?? null, after: b?.value.slice(0, 1000) ?? null });
  }
  const retained: string[] = [];
  const archiveNames = new Set([...before.entries.keys(), ...after.entries.keys()]);
  for (const name of archiveNames) {
    if (name === before.mainName || name === after.mainName) continue;
    if (allow && (name === 'score_style.mss' || previewEntry(name) || (!before.zipped && name === 'META-INF/container.xml'))) continue;
    const a = before.entries.get(name), b = after.entries.get(name);
    if (a && b && a.equals(b)) retained.push(name);
    else push({ path: `/archive/${name}`, kind: !a ? 'added' : !b ? 'removed' : 'changed', before: a ? `${a.length} octets` : null, after: b ? `${b.length} octets` : null });
  }
  const elementCounts: Record<string, number> = {}, unknown = new Set<string>();
  for (const element of walk(scoreOf(before.document))) {
    if (element.tagName === 'Style' || hasAncestor(element, 'Style')) continue;
    elementCounts[element.tagName] = (elementCounts[element.tagName] ?? 0) + 1;
    if (!KNOWN.has(element.tagName)) unknown.add(element.tagName);
  }
  const features: [string, string[]][] = [['notes et hauteurs', ['Note', 'pitch', 'tpc']], ['durées et silences', ['durationType', 'duration', 'Rest']], ['voix et ordre des événements', ['voice']], ['tuplets', ['Tuplet']], ['liaisons et spanners', ['Spanner', 'Tie', 'Slur']], ['reprises et fins alternatives', ['startRepeat', 'endRepeat', 'Volta', 'Jump', 'Marker']], ['nuances et articulations', ['Dynamic', 'Articulation', 'Ornament']], ['pédale', ['Pedal']], ['tempo', ['Tempo']], ['texte musical et paroles', ['StaffText', 'SystemText', 'Lyrics', 'RehearsalMark']], ['réglages locaux et sauts', ['offset', 'LayoutBreak', 'userStretch']]];
  return { ruleVersion: EDITORIAL_RULE_VERSION, safe: differenceCount === 0, reviewRequired: true, comparedNodeCount: left.length, differences, differencesTruncated: differenceCount > differences.length,
    allowedScopes: allow ? ['Score/Style : présentation globale hors champs de lecture et d’harmonie protégés', 'Score/metaTag[name=workTitle|subtitle|composer|arranger|copyright]', 'Première portée, VBox avant la première mesure : géométrie et textes de rôles éditoriaux ; autres objets conservés', 'Archive : score_style.mss et suppression des miniatures devenues anciennes'] : [],
    coverage: { method: 'ordered-xml-identity', elementCounts, testedFeatures: features.filter(([, tags]) => tags.some(tag => elementCounts[tag])).map(([name]) => name), unknownElements: [...unknown].sort(), preservedArchiveEntries: retained.sort() }, limitations: [...LIMITATIONS] };
}
function hasAncestor(node: Element, tag: string): boolean { let parent = node.parentNode; while (parent?.nodeType === 1) { if ((parent as Element).tagName === tag) return true; parent = parent.parentNode; } return false; }

/** Approximate width is deliberately conservative. It is a reflow rule, never a font measurement or visual approval. */
function estimatedEm(value: string): number {
  let width = 0;
  for (const character of value.normalize('NFC')) {
    if (/\p{Mark}/u.test(character)) continue;
    width += /\s/.test(character) ? 0.32 : /[ilI!|.,:;'`]/.test(character) ? 0.32 : /[MW@#%&]/.test(character) ? 0.95 : /[A-ZÀ-ÖØ-Þ]/.test(character) ? 0.72 : /[\u0000-\u024f0-9]/.test(character) ? 0.57 : 1.05;
  }
  return width;
}
function wrapHeader(value: string, fontPt: number, widthPt: number): string[] {
  const lines: string[] = [];
  for (const paragraph of value.split('\n')) {
    let line = '';
    for (const word of paragraph.trim().split(/\s+/).filter(Boolean)) {
      const candidate = line ? `${line} ${word}` : word;
      if (estimatedEm(candidate) * fontPt <= widthPt) { line = candidate; continue; }
      if (line) { lines.push(line); line = ''; }
      let part = '';
      // Extremely long unbroken words are split visibly instead of overflowing outside the page.
      for (const character of word) {
        if (part && estimatedEm(part + character) * fontPt > widthPt) { lines.push(part); part = character; }
        else part += character;
      }
      line = part;
    }
    if (line) lines.push(line);
  }
  return lines;
}
function normalizeHeaderStyle(style: Element, prefix: string, fontPt: number): void {
  childSet(style, `${prefix}FontSize`, String(fontPt));
  childSet(style, `${prefix}FontSpatiumDependent`, '0');
  childSet(style, `${prefix}Align`, 'center,top');
  const offset = childSet(style, `${prefix}Offset`, ''); offset.setAttribute('x', '0'); offset.setAttribute('y', '0');
  childSet(style, `${prefix}OffsetType`, '0');
  childSet(style, `${prefix}LineSpacing`, '1.2');
}
/** Independent vertical boxes avoid inherited absolute offsets and reserve real layout height for every role. */
function buildReflowedHeader(document: Document, style: Element, credits: ScoreCredits, warnings: string[]): { frames: Element[]; layout: EditorialHeaderLayout } {
  const widthMm = Number(direct(style, 'pagePrintableWidth')?.textContent ?? '7') * 25.4;
  const spatiumMm = Number(direct(style, 'spatium')?.textContent ?? '1.8');
  if (!Number.isFinite(widthMm) || widthMm <= 20 || !Number.isFinite(spatiumMm) || spatiumMm <= 0) fail('dimensions de bandeau invalides.');
  const widthPt = widthMm / 25.4 * 72 * 0.9;
  // Prefer the reference's two-column band when short unbroken credits leave a real estimated gap.
  // This branch never changes a stacked case containing a subtitle or arranger.
  if (!credits.subtitle && !credits.arranger && credits.composer && !/[\r\n]/.test(credits.title + credits.composer)) {
    let compactTitlePt = Math.min(36, Math.max(28, Number(direct(style, 'titleFontSize')?.textContent ?? '36')));
    const compactCreditPt = Math.min(20, Math.max(12, Number(direct(style, 'composerFontSize')?.textContent ?? '20')));
    const gapPt = 24;
    while (estimatedEm(credits.title) * compactTitlePt + estimatedEm(credits.composer) * compactCreditPt + gapPt > widthPt && compactTitlePt > 28) compactTitlePt--;
    const titleWidth = estimatedEm(credits.title) * compactTitlePt, creditWidth = estimatedEm(credits.composer) * compactCreditPt;
    if (titleWidth + creditWidth + gapPt <= widthPt && titleWidth <= widthPt * 0.6 && creditWidth <= widthPt * 0.6) {
      const subtitleFontPt = 12, heightMm = Math.max(22, compactTitlePt * 25.4 / 72 * 1.1 + 6);
      normalizeHeaderStyle(style, 'title', compactTitlePt); childSet(style, 'titleAlign', 'left,center'); childSet(style, 'titlePosition', 'left');
      normalizeHeaderStyle(style, 'composer', compactCreditPt); childSet(style, 'composerAlign', 'right,center'); childSet(style, 'composerPosition', 'right');
      normalizeHeaderStyle(style, 'subTitle', subtitleFontPt);
      // MuseScore's frame attachment (Position) is independent of text alignment (Align).
      // Inherited titlePosition=center and lyricistPosition=left would move these objects into the wrong columns.
      childSet(style, 'lyricistPosition', 'center'); childSet(style, 'lyricistAlign', 'center,center');
      const separatorOffset = childSet(style, 'lyricistOffset', ''); separatorOffset.setAttribute('x', '0'); separatorOffset.setAttribute('y', '0');
      const frame = document.createElement('VBox'); childSet(frame, 'height', (heightMm / spatiumMm).toFixed(5)); childSet(frame, 'boxAutoSize', '0'); childSet(frame, 'topGap', '0'); childSet(frame, 'bottomGap', '0');
      const rule = '_'.repeat(Math.max(8, Math.min(120, Math.floor(widthPt / (subtitleFontPt * 0.5)))));
      const object = (role: string, value: string, fontPt: number, align: string): Element => {
        const text = makeText(document, role, value); childSet(text, 'size', String(fontPt)); childSet(text, 'align', align); childSet(text, 'autoplace', '0');
        const offset = childSet(text, 'offset', ''); offset.setAttribute('x', '0'); offset.setAttribute('y', '0'); frame.appendChild(text); return text;
      };
      object('subtitle', rule, subtitleFontPt, 'center,top');
      object('title', credits.title, compactTitlePt, 'left,center');
      object('composer', credits.composer, compactCreditPt, 'right,center');
      // The model's small dotted separator is decorative and never receives an author's name.
      object('poet', Array.from({ length: 12 }, () => '●').join('\n'), 2, 'center,center');
      object('subtitle', rule, subtitleFontPt, 'center,bottom');
      const layout: EditorialHeaderLayout = { rule: 'compact-header-1', units: 'millimetres-and-points', widthMm: Math.round(widthMm * 1000) / 1000, heightMm: Math.round(heightMm * 1000) / 1000, titleFontPt: compactTitlePt, titleLines: [credits.title], subtitleFontPt, subtitleLines: [], creditFontPt: compactCreditPt, composerLines: [credits.composer], arrangerLines: [], widthMethod: 'conservative-character-estimate', reference: 'Deux colonnes du modèle : titre à gauche, compositeur à droite, deux filets et séparateur pointillé décoratif. Offsets d’exemple réinitialisés ; marge de largeur 10 % et intervalle estimé de 24 pt. Page en pouces × 25,4 ; points × 25,4/72 ; hauteur VBox en spatiums. Mesure de police réelle non disponible : vérifier le PDF.' };
      warnings.push(`Bandeau compact : titre ${compactTitlePt} pt à gauche, compositeur ${compactCreditPt} pt à droite ; intervalle réservé estimé de 24 pt, hauteur ${layout.heightMm} mm. Largeur estimée, contrôle PDF requis.`);
      return { frames: [frame], layout };
    }
  }
  const oneLineSize = Math.floor(widthPt / Math.max(1, estimatedEm(credits.title)));
  let titleFontPt = oneLineSize >= 26 ? Math.min(36, oneLineSize) : credits.title.length <= 65 ? 30 : 26;
  let titleLines = wrapHeader(credits.title, titleFontPt, widthPt);
  while (titleLines.length > 3 && titleFontPt > 18) { titleFontPt -= 2; titleLines = wrapHeader(credits.title, titleFontPt, widthPt); }
  const subtitleFontPt = 12, creditFontPt = 14;
  const subtitleLines = wrapHeader(credits.subtitle, subtitleFontPt, widthPt);
  const composerLines = wrapHeader(credits.composer, creditFontPt, widthPt);
  const arrangerLines = wrapHeader(credits.arranger ? `Arrangement : ${credits.arranger}` : '', creditFontPt, widthPt);
  normalizeHeaderStyle(style, 'title', titleFontPt);
  normalizeHeaderStyle(style, 'subTitle', subtitleFontPt);
  normalizeHeaderStyle(style, 'composer', creditFontPt);
  const frames: Element[] = []; let heightMm = 0;
  function block(role: string, lines: string[], fontPt: number, paddingMm = 1.2): void {
    if (!lines.length) return;
    const height = lines.length * fontPt * 25.4 / 72 * 1.35 + paddingMm;
    const frame = document.createElement('VBox'); childSet(frame, 'height', (height / spatiumMm).toFixed(5));
    childSet(frame, 'boxAutoSize', '0'); childSet(frame, 'topGap', '0'); childSet(frame, 'bottomGap', '0');
    const object = makeText(document, role, lines.join('\n'));
    const offset = childSet(object, 'offset', ''); offset.setAttribute('x', '0'); offset.setAttribute('y', '0');
    childSet(object, 'align', 'center,top'); childSet(object, 'size', String(fontPt)); childSet(object, 'autoplace', '0');
    frame.appendChild(object); frames.push(frame); heightMm += height;
  }
  // Preserve the two thin horizontal rules of the personal model. Their conservative extent follows the new printable width.
  const ruleCharacters = Math.max(8, Math.min(90, Math.floor(widthPt / (subtitleFontPt * 0.68))));
  const rule = '_'.repeat(ruleCharacters);
  block('subtitle', [rule], subtitleFontPt, 0.4);
  block('title', titleLines, titleFontPt, 1.5);
  block('subtitle', subtitleLines, subtitleFontPt, 1.2);
  block('composer', composerLines, creditFontPt, 0.8);
  block('composer', arrangerLines, creditFontPt, 0.8);
  block('subtitle', [rule], subtitleFontPt, 0.4);
  const layout: EditorialHeaderLayout = { rule: 'stacked-header-1', units: 'millimetres-and-points', widthMm: Math.round(widthMm * 1000) / 1000, heightMm: Math.round(heightMm * 1000) / 1000, titleFontPt, titleLines, subtitleFontPt, subtitleLines, creditFontPt, composerLines, arrangerLines, widthMethod: 'conservative-character-estimate', reference: 'Polices du modèle conservées ; positions absolues réinitialisées. Page en pouces × 25,4 ; corps en points × 25,4/72 ; hauteurs VBox en spatiums du style. Estimation de largeur avec marge de 10 %, à vérifier sur PDF.' };
  warnings.push(`Bandeau recomposé : titre ${titleFontPt} pt sur ${titleLines.length} ligne(s), sous-titre ${subtitleLines.length}, compositeur ${composerLines.length}, arrangeur ${arrangerLines.length} ; hauteur réservée ${layout.heightMm} mm. Largeur estimée, contrôle PDF requis.`);
  if (titleLines.length > 3 || subtitleLines.length > 3 || composerLines.length > 3 || arrangerLines.length > 3 || heightMm > 80) warnings.push(`Bandeau très développé : ${titleLines.length} lignes de titre, ${composerLines.length + arrangerLines.length} lignes de crédits et ${layout.heightMm} mm réservés ; contrôler la place disponible avant la première portée.`);
  return { frames, layout };
}

export interface TransformEditorialOptions { styleOverrides?: Record<string, string>; availableFonts?: string[] }
export interface EditorialTransformResult { bytes: Buffer; extension: '.mscz'; comparison: EditorialComparison; warnings: string[]; headerLayout: EditorialHeaderLayout }
export function transformEditorialScore(inputBytes: Buffer, extension: string, profile: CompiledEditorialProfile, inputCredits: ScoreCredits, options: TransformEditorialOptions = {}): EditorialTransformResult {
  const credits = validateScoreCredits(inputCredits), overrides = validateEditorialOverrides(options.styleOverrides);
  if (!profile || profile.summary?.ruleVersion !== EDITORIAL_RULE_VERSION || !Array.isArray(profile.headerFramesXml) || profile.headerFramesXml.length > 20) fail('profil absent ou version de règles incompatible.');
  const input = readNative(inputBytes, extension), document = input.document, score = scoreOf(document), staff = firstStaff(document), warnings: string[] = [];
  const profileStyle = parseFragment(profile.styleXml, 'Style'), sanitized = cleanProfileStyle(profileStyle);
  if (xml(profileStyle) !== xml(sanitized.element)) fail('le profil contient un style non assaini.');
  const targetStyle = document.importNode(profileStyle, true) as Element;
  const sourceStyle = direct(score, 'Style') ?? (input.entries.has('score_style.mss') ? direct(parse(input.entries.get('score_style.mss')!).documentElement!, 'Style') : undefined);
  const declaredFields = new Set(elements(profileStyle).map(field => field.tagName));
  if (sourceStyle) for (const field of elements(sourceStyle).filter(field => SEMANTIC_STYLE.test(field.tagName) || !declaredFields.has(field.tagName))) {
    targetStyle.appendChild(document.importNode(field, true));
    if (!SEMANTIC_STYLE.test(field.tagName)) warnings.push(`Champ de style propre à la source conservé : ${field.tagName}.`);
  }
  for (const [key, value] of Object.entries(overrides)) childSet(targetStyle, key, value);
  const pageWidth = Number(direct(targetStyle, 'pageWidth')?.textContent ?? 8.27), printable = Number(direct(targetStyle, 'pagePrintableWidth')?.textContent ?? 7);
  if (!Number.isFinite(pageWidth) || !Number.isFinite(printable) || printable > pageWidth || printable <= 0) fail('largeur imprimable incohérente avec la page.');
  for (const old of elements(score).filter(child => child.tagName === 'Style')) score.removeChild(old);
  score.insertBefore(targetStyle, elements(score).find(child => ['Part', 'Staff'].includes(child.tagName)) ?? null);
  for (const key of Object.keys(META_CREDITS)) {
    for (const old of elements(score).filter(child => child.tagName === 'metaTag' && child.getAttribute('name') === key)) score.removeChild(old);
    const tag = document.createElement('metaTag'); tag.setAttribute('name', key); textSet(tag, credits[META_CREDITS[key]!]); score.insertBefore(tag, targetStyle);
  }
  // Existing header-only text is replaced, but any non-editorial object remains structurally identical.
  for (const frame of leadingFrames(staff)) {
    const retained = elements(frame).filter(child => !FRAME_GEOMETRY.has(child.tagName) && child.tagName !== 'eid' && !editorialText(child));
    if (!retained.length) staff.removeChild(frame);
    else {
      for (const child of elements(frame)) if (editorialText(child)) frame.removeChild(child);
      warnings.push('Le bandeau source contient des objets non éditoriaux : ils ont été conservés et doivent être vérifiés visuellement.');
    }
  }
  const substitutions: Record<string, string> = { '{{title}}': credits.title, '{{subtitle}}': credits.subtitle, '{{composer}}': credits.composer, '{{arranger}}': credits.arranger ? `Arrangement : ${credits.arranger}` : '', '{{composerAndArranger}}': [credits.composer, credits.arranger ? `Arrangement : ${credits.arranger}` : ''].filter(Boolean).join('\n'), '{{copyright}}': credits.copyright };
  const insertion = staff.firstChild;
  for (const frameXml of profile.headerFramesXml) {
    const raw = parseFragment(frameXml, 'VBox');
    // Persisted profile assets are rechecked, so a modified JSON cannot smuggle notes or model text into a candidate.
    for (const child of elements(raw)) {
      if (FRAME_GEOMETRY.has(child.tagName) && !elements(child).length) continue;
      if (child.tagName !== 'Text' || elements(child).some(part => !TEXT_GEOMETRY.has(part.tagName) && part.tagName !== 'text')) fail('objet interdit dans le bandeau du profil.');
      const content = direct(child, 'text'); if (!content) fail('texte de profil incomplet.');
      const value = content!.textContent ?? '';
      if (!decorativeText(child) && !Object.hasOwn(substitutions, value)) fail('texte fixe de modèle interdit dans le profil.');
      if (Object.hasOwn(substitutions, value)) textSet(content!, substitutions[value]!);
    }
  }
  const header = buildReflowedHeader(document, targetStyle, credits, warnings);
  for (const frame of header.frames) staff.insertBefore(frame, insertion);
  if (options.availableFonts) {
    for (const font of profile.summary.fontNames) if (!options.availableFonts.some(value => value.toLocaleLowerCase() === font.toLocaleLowerCase())) warnings.push(`Police indisponible : ${font}.`);
  } else warnings.push('Disponibilité des polices non vérifiée dans ce traitement.');
  if (!credits.composer) warnings.push('Compositeur non renseigné ; les autres rôles de la source sont conservés séparément.');
  if (!credits.copyright) warnings.push('Copyright non renseigné ; le pied de page dynamique sera vide pour ce rôle.');
  const entries = new Map(input.entries);
  entries.set(input.mainName, Buffer.from(xml(document)));
  const styleDoc = document.implementation.createDocument(null, 'museScore', null); styleDoc.documentElement!.setAttribute('version', document.documentElement!.getAttribute('version') ?? '4.70'); styleDoc.documentElement!.appendChild(styleDoc.importNode(targetStyle, true));
  entries.set('score_style.mss', Buffer.from(xml(styleDoc)));
  for (const name of entries.keys()) if (previewEntry(name)) entries.delete(name);
  if (!input.zipped) entries.set('META-INF/container.xml', Buffer.from(`<?xml version="1.0" encoding="UTF-8"?><container><rootfiles><rootfile full-path="score.mscx"/></rootfiles></container>`));
  const bytes = writeScoreArchive(entries), comparison = compareEditorialScores(inputBytes, extension, bytes, '.mscz', { allowEditorialChanges: true });
  comparison.headerLayout = header.layout;
  if (comparison.coverage.unknownElements.length) warnings.push(`Éléments conservés sans interprétation : ${comparison.coverage.unknownElements.join(', ')}.`);
  if (!comparison.safe) warnings.push('Différence hors périmètre éditorial autorisé : adoption interdite.');
  return { bytes, extension: '.mscz', comparison, warnings: [...new Set(warnings)], headerLayout: header.layout };
}
