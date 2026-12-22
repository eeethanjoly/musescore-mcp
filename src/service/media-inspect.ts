import { PDFArray, PDFDict, PDFDocument, PDFName, PDFStream } from 'pdf-lib';
import { MPEGDecoder } from 'mpg123-decoder';

const MAX_BYTES = 50 * 1024 * 1024;
const MAX_PAGES = 1000;
const MAX_SECONDS = 30 * 60;
const AUDIO_CHUNK_BYTES = 16 * 1024;
const SILENCE_AMPLITUDE = 1e-5;
export interface MediaInspectionOptions { signal?: AbortSignal }

export interface PdfFontInspection { name: string; embedded: boolean; base14: boolean; subtype: string | null }
export interface PdfInspection { pageCount: number; pages: { width: number; height: number }[]; title: string | null; fonts: PdfFontInspection[]; warnings: string[] }
export interface Mp3Inspection {
  durationSeconds: number; sampleRate: number; channels: number; peak: number; rms: number;
  clippedSamples: number; silent: boolean; trailingSilenceSeconds: number; sampleFrames: number;
  decoder: 'mpg123-decoder'; warnings: string[]; limitations: string[];
}

function fail(message: string): never { throw new Error(`Sortie refusée : ${message}`); }
function validateBytes(bytes: Buffer, label: string): void {
  if (!Buffer.isBuffer(bytes) || bytes.length < 8 || bytes.length > MAX_BYTES) fail(`${label} absent, vide ou supérieur à 50 Mo.`);
}
async function inspectFonts(document: PDFDocument, warnings: string[], options: MediaInspectionOptions): Promise<PdfFontInspection[]> {
  const fonts = new Map<string, PdfFontInspection>(), seenResources = new Set<PDFDict>();
  let inspected = 0, inspectedFonts = 0;
  const base14 = new Set(['Courier', 'Courier-Bold', 'Courier-Oblique', 'Courier-BoldOblique', 'Helvetica', 'Helvetica-Bold', 'Helvetica-Oblique', 'Helvetica-BoldOblique', 'Times-Roman', 'Times-Bold', 'Times-Italic', 'Times-BoldItalic', 'Symbol', 'ZapfDingbats']);
  function embedding(font: PDFDict, visited = new Set<PDFDict>()): boolean {
    if (visited.has(font) || visited.size > 20) return false;
    visited.add(font);
    if (font.lookupMaybe(PDFName.of('Subtype'), PDFName)?.decodeText() === 'Type3' && font.lookupMaybe(PDFName.of('CharProcs'), PDFDict)) return true;
    const descriptor = font.lookupMaybe(PDFName.of('FontDescriptor'), PDFDict);
    if (descriptor && ['FontFile', 'FontFile2', 'FontFile3'].some(name => descriptor.lookup(PDFName.of(name)) instanceof PDFStream)) return true;
    const descendants = font.lookupMaybe(PDFName.of('DescendantFonts'), PDFArray);
    if (descendants) for (let index = 0; index < Math.min(20, descendants.size()); index++) { const child = descendants.lookupMaybe(index, PDFDict); if (child && embedding(child, visited)) return true; }
    return false;
  }
  try {
    const pending = document.getPages().map(page => page.node.Resources());
    resourceScan: while (pending.length) {
      options.signal?.throwIfAborted();
      const value = pending.pop();
      if (!value || seenResources.has(value)) continue;
      if (++inspected > 5000) { warnings.push('Inspection des ressources de police limitée à 5 000 dictionnaires ; couverture des polices incomplète.'); break; }
      seenResources.add(value);
      const fontResources = value.lookupMaybe(PDFName.of('Font'), PDFDict);
      if (fontResources) for (const [key] of fontResources.entries()) {
        if (++inspectedFonts > 5000) { warnings.push('Inspection limitée à 5 000 références de police ; couverture des polices incomplète.'); break resourceScan; }
        const font = fontResources.lookupMaybe(key, PDFDict); if (!font) continue;
        const name = (font.lookupMaybe(PDFName.of('BaseFont'), PDFName)?.decodeText() ?? key.decodeText()).slice(0, 300);
        const record = { name, embedded: embedding(font), base14: base14.has(name.replace(/^[A-Z]{6}\+/, '')), subtype: font.lookupMaybe(PDFName.of('Subtype'), PDFName)?.decodeText() ?? null };
        fonts.set(`${record.name}:${record.embedded}:${record.subtype}`, record);
      }
      const objects = value.lookupMaybe(PDFName.of('XObject'), PDFDict);
      if (objects) for (const [key] of objects.entries()) {
        const object = objects.lookup(key);
        if (object instanceof PDFStream) {
          if (pending.length >= 5000) { warnings.push('Inspection des ressources imbriquées limitée ; couverture des polices incomplète.'); break resourceScan; }
          pending.push(object.dict.lookupMaybe(PDFName.of('Resources'), PDFDict));
        }
      }
      if (inspected % 32 === 0) await new Promise<void>(resolve => setImmediate(resolve));
    }
  } catch { options.signal?.throwIfAborted(); warnings.push('Certaines ressources de police PDF ne sont pas interprétables ; couverture des polices incomplète.'); }
  let unembeddedFonts = 0;
  for (const font of fonts.values()) if (!font.embedded) {
    unembeddedFonts++;
    if (unembeddedFonts <= 100) warnings.push(font.base14 ? `Police PDF de base non embarquée : ${font.name} ; le lecteur fournit son rendu standard.` : `Police PDF sans programme embarqué identifié : ${font.name} ; vérifier le rendu et une éventuelle substitution.`);
  }
  if (unembeddedFonts > 100) warnings.push(`${unembeddedFonts - 100} autre(s) police(s) sans programme embarqué identifié ; consulter la liste des polices.`);
  return [...fonts.values()].sort((a, b) => a.name.localeCompare(b.name));
}

/** Parse the complete PDF object graph; a successful command or a PDF-looking header does not suffice. */
export async function inspectPdf(bytes: Buffer, options: MediaInspectionOptions = {}): Promise<PdfInspection> {
  options.signal?.throwIfAborted();
  validateBytes(bytes, 'PDF');
  if (!/^%PDF-(?:1\.[0-7]|2\.0)(?:\r|\n|\s)/.test(bytes.subarray(0, 16).toString('latin1'))) fail('en-tête PDF invalide.');
  if (!/%%EOF[\t\r\n ]*$/.test(bytes.subarray(Math.max(0, bytes.length - 1024)).toString('latin1'))) fail('PDF tronqué ou fin de fichier invalide.');
  let document: PDFDocument;
  try { document = await PDFDocument.load(bytes, { ignoreEncryption: false, throwOnInvalidObject: true, updateMetadata: false, parseSpeed: 100 }); }
  catch { options.signal?.throwIfAborted(); fail('PDF illisible, chiffré ou structure invalide.'); }
  options.signal?.throwIfAborted();
  if (document!.isEncrypted) fail('PDF chiffré ou protégé par mot de passe.');
  let pages: { width: number; height: number }[];
  let title: string | undefined;
  try {
    const rawPages = document!.getPages();
    if (!rawPages.length || rawPages.length > MAX_PAGES) fail('PDF sans page ou supérieur à 1 000 pages.');
    pages = [];
    for (const [index, page] of rawPages.entries()) {
      options.signal?.throwIfAborted();
      const { width, height } = page.getSize();
      if (![width, height].every(value => Number.isFinite(value) && value > 0 && value <= 14400)) fail('dimensions de page PDF invalides ou hors limite.');
      pages.push({ width, height });
      if (index % 50 === 49) await new Promise<void>(resolve => setImmediate(resolve));
    }
    title = document!.getTitle();
  } catch (error) {
    options.signal?.throwIfAborted();
    if (error instanceof Error && error.message.startsWith('Sortie refusée :')) throw error;
    fail('arbre de pages ou propriétés PDF illisibles.');
  }
  const warnings: string[] = [];
  if (bytes.length >= 15_000_000) warnings.push('PDF de 15 Mo ou davantage : les consignes publiques ArrangeMe demandent un fichier plus léger ; limite exacte du formulaire à vérifier.');
  if (title && title.length > 2000) warnings.push('Le titre des propriétés PDF dépasse 2 000 caractères ; seul son début est présenté.');
  const fonts = await inspectFonts(document!, warnings, options);
  options.signal?.throwIfAborted();
  return { pageCount: pages!.length, pages: pages!, title: title ? title.slice(0, 2000) : null, fonts, warnings: [...new Set(warnings)] };
}

interface Mp3Frames { start: number; end: number; frameCount: number; sampleRate: number; channels: number; containerSamples: number; declaredFrames: number | null }

/** Strict bounded MPEG Layer III frame chain, including final frame lengths and optional ID3 tags. */
function scanMp3(bytes: Buffer): Mp3Frames {
  let start = 0, end = bytes.length;
  if (bytes.subarray(0, 3).toString('ascii') === 'ID3') {
    if (bytes.length < 10 || ![2, 3, 4].includes(bytes[3]!) || bytes[4] === 0xff || bytes.subarray(6, 10).some(byte => byte & 0x80)) fail('en-tête ID3 invalide.');
    const length = bytes[6]! * 0x200000 + bytes[7]! * 0x4000 + bytes[8]! * 0x80 + bytes[9]!;
    start = 10 + length + (bytes[3] === 4 && (bytes[5]! & 0x10) ? 10 : 0);
    if (start >= end) fail('tag ID3 tronqué ou sans données audio.');
  }
  if (end - start >= 128 && bytes.subarray(end - 128, end - 125).toString('ascii') === 'TAG') end -= 128;
  let cursor = start, frameCount = 0, sampleRate = 0, channels = 0, containerSamples = 0, declaredFrames: number | null = null;
  while (cursor < end) {
    if (cursor + 4 > end || bytes[cursor] !== 0xff || (bytes[cursor + 1]! & 0xe0) !== 0xe0) fail(`chaîne de trames MP3 invalide à l’octet ${cursor}.`);
    const second = bytes[cursor + 1]!, third = bytes[cursor + 2]!, fourth = bytes[cursor + 3]!;
    const version = (second >>> 3) & 3, layer = (second >>> 1) & 3, bitrateIndex = third >>> 4, rateIndex = (third >>> 2) & 3;
    if (version === 1 || layer !== 1 || bitrateIndex === 0 || bitrateIndex === 15 || rateIndex === 3 || (fourth & 3) === 2) fail('format MPEG réservé, libre ou autre que Layer III non pris en charge.');
    const rates = [44100, 48000, 32000], rate = rates[rateIndex]! / (version === 3 ? 1 : version === 2 ? 2 : 4);
    const bitrates = version === 3 ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320] : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
    const frameLength = Math.floor((version === 3 ? 144000 : 72000) * bitrates[bitrateIndex]! / rate) + ((third >>> 1) & 1);
    const frameChannels = (fourth >>> 6) === 3 ? 1 : 2;
    if (frameLength < 24 || cursor + frameLength > end) fail('dernière trame MP3 tronquée.');
    if (sampleRate && (rate !== sampleRate || frameChannels !== channels)) fail('fréquence ou nombre de canaux changeant au milieu du MP3.');
    sampleRate = rate; channels = frameChannels;
    if (frameCount === 0) {
      const crcLength = (second & 1) ? 0 : 2;
      const sideInformation = version === 3 ? channels === 1 ? 17 : 32 : channels === 1 ? 9 : 17;
      const xing = cursor + 4 + crcLength + sideInformation;
      if (xing + 12 <= cursor + frameLength && ['Xing', 'Info'].includes(bytes.subarray(xing, xing + 4).toString('ascii')) && (bytes.readUInt32BE(xing + 4) & 1)) {
        declaredFrames = bytes.readUInt32BE(xing + 8);
        if (!declaredFrames) fail('nombre de trames Xing invalide.');
      }
    }
    frameCount++; containerSamples += version === 3 ? 1152 : 576;
    // A complete frame chain may include a metadata frame plus encoder delay/padding.
    // Decoded PCM below remains strictly limited to 30 minutes.
    if (containerSamples / sampleRate > MAX_SECONDS + 2) fail('audio supérieur à 30 minutes.');
    cursor += frameLength;
  }
  if (frameCount < 2 || !sampleRate) fail('MP3 trop court ou dépourvu de trames audio exploitables.');
  if (declaredFrames !== null && frameCount !== declaredFrames && frameCount !== declaredFrames + 1) fail('nombre de trames différent du marqueur Xing ; MP3 tronqué ou incohérent.');
  return { start, end, frameCount, sampleRate, channels, containerSamples, declaredFrames };
}

/** Decode small compressed chunks and reduce PCM immediately; no full-length PCM buffer is retained. */
export async function inspectMp3(bytes: Buffer, options: MediaInspectionOptions = {}): Promise<Mp3Inspection> {
  options.signal?.throwIfAborted();
  validateBytes(bytes, 'MP3');
  const frames = scanMp3(bytes), decoder = new MPEGDecoder({ enableGapless: true });
  let ready = false, sampleFrames = 0, peak = 0, squareSum = 0, clippedSamples = 0, lastActiveFrame = -1;
  try {
    await decoder.ready; ready = true;
    for (let offset = frames.start; offset < frames.end; offset += AUDIO_CHUNK_BYTES) {
      options.signal?.throwIfAborted();
      const decoded = decoder.decode(bytes.subarray(offset, Math.min(frames.end, offset + AUDIO_CHUNK_BYTES)));
      if (decoded.errors.length) fail(`erreur de décodage MP3 (${decoded.errors[0]!.message.slice(0, 180)}).`);
      if (!decoded.samplesDecoded) continue;
      if (decoded.sampleRate !== frames.sampleRate || decoded.channelData.length < frames.channels || !Number.isSafeInteger(decoded.samplesDecoded) || decoded.samplesDecoded < 0) fail('résultat de décodage MP3 incohérent.');
      for (let channel = 0; channel < frames.channels; channel++) if (decoded.channelData[channel]!.length !== decoded.samplesDecoded) fail('échantillons MP3 incomplets.');
      for (let index = 0; index < decoded.samplesDecoded; index++) {
        let active = false;
        for (let channel = 0; channel < frames.channels; channel++) {
          const value = decoded.channelData[channel]![index]!;
          if (!Number.isFinite(value)) fail('échantillon audio non fini.');
          const absolute = Math.abs(value); peak = Math.max(peak, absolute); squareSum += value * value;
          if (absolute >= 1) clippedSamples++;
          if (absolute > SILENCE_AMPLITUDE) active = true;
        }
        if (active) lastActiveFrame = sampleFrames + index;
      }
      sampleFrames += decoded.samplesDecoded;
      if (sampleFrames / frames.sampleRate > MAX_SECONDS) fail('audio décodé supérieur à 30 minutes.');
      // Let the service handle cancellation and CRUD between bounded PCM chunks.
      if (((offset - frames.start) / AUDIO_CHUNK_BYTES) % 16 === 15) await new Promise<void>(resolve => setImmediate(resolve));
    }
  } catch (error) {
    options.signal?.throwIfAborted();
    if (error instanceof Error && error.message.startsWith('Sortie refusée :')) throw error;
    fail('MP3 illisible ou échec du décodeur audio.');
  } finally { if (ready) decoder.free(); }
  if (!sampleFrames || sampleFrames / frames.sampleRate < 0.1) fail('aucun signal audio de durée exploitable.');
  const durationSeconds = sampleFrames / frames.sampleRate, rms = Math.sqrt(squareSum / (sampleFrames * frames.channels));
  const silent = peak <= SILENCE_AMPLITUDE, trailingSilenceSeconds = Math.max(0, (sampleFrames - lastActiveFrame - 1) / frames.sampleRate);
  const warnings: string[] = [];
  if (silent) warnings.push('Audio techniquement silencieux : amplitude entière sous 0,00001 (−100 dBFS).');
  if (clippedSamples) warnings.push(`${clippedSamples} échantillon(s) décodé(s) au niveau de pleine échelle ou au-delà ; saturation possible à écouter.`);
  if (trailingSilenceSeconds >= 3 && !silent) warnings.push(`Silence final détecté : ${trailingSilenceSeconds.toFixed(1)} s au seuil de −100 dBFS ; vérifier les mesures et les résonances finales.`);
  if (bytes.length > 30_000_000) warnings.push('MP3 supérieur à 30 Mo : limite publique de la vente de MP3 autonomes ; limites de la démonstration associée au PDF à vérifier séparément.');
  return { durationSeconds, sampleRate: frames.sampleRate, channels: frames.channels, peak, rms, clippedSamples, silent, trailingSilenceSeconds, sampleFrames, decoder: 'mpg123-decoder', warnings,
    limitations: ['Mesures calculées sur les échantillons PCM réellement décodés, avec lecture gapless quand le marqueur Xing/LAME le permet.', 'Le seuil de silence est 0,00001 en amplitude absolue ; les canaux d’un MP3 mono sont comptés une seule fois.', 'Ces mesures ne prouvent ni la correspondance des notes, reprises, tempos et pédales avec la partition, ni la fidélité subjective du piano. Une écoute humaine reste requise.'] };
}
