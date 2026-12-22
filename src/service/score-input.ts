import { inflateRawSync } from 'node:zlib';

const MAX_EXPANDED = 64 * 1024 * 1024;
const MAX_ENTRIES = 1000;
const utf8 = new TextDecoder('utf-8', { fatal: true });


function fail(message: string): never { throw new Error(`Partition refusée : ${message}`); }

/** No files are extracted. Every ZIP member is bounded and checked before a score is accepted. */
export function unzipScoreArchive(bytes: Buffer): Map<string, Buffer> {
  let end = -1;
  for (let at = bytes.length - 22; at >= Math.max(0, bytes.length - 65557); at--) {
    if (bytes.readUInt32LE(at) === 0x06054b50 && at + 22 + bytes.readUInt16LE(at + 20) === bytes.length) { end = at; break; }
  }
  if (end < 0) fail('archive ZIP invalide.');
  const count = bytes.readUInt16LE(end + 10), directorySize = bytes.readUInt32LE(end + 12), directory = bytes.readUInt32LE(end + 16);
  if (bytes.readUInt16LE(end + 4) || bytes.readUInt16LE(end + 6) || bytes.readUInt16LE(end + 8) !== count || count === 65535 || directory === 0xffffffff || directorySize === 0xffffffff) fail('archive multi-disque ou ZIP64 non prise en charge.');
  if (!count || count > MAX_ENTRIES || directory + directorySize !== end) fail('nombre d’entrées ou répertoire ZIP invalide.');
  const entries = new Map<string, Buffer>();
  const ranges: [number, number][] = [];
  let cursor = directory, total = 0;
  for (let index = 0; index < count; index++) {
    if (cursor + 46 > end || bytes.readUInt32LE(cursor) !== 0x02014b50) fail('répertoire ZIP tronqué.');
    const flags = bytes.readUInt16LE(cursor + 8), method = bytes.readUInt16LE(cursor + 10), crc = bytes.readUInt32LE(cursor + 16);
    const compressed = bytes.readUInt32LE(cursor + 20), expanded = bytes.readUInt32LE(cursor + 24);
    const nameLength = bytes.readUInt16LE(cursor + 28), extraLength = bytes.readUInt16LE(cursor + 30), commentLength = bytes.readUInt16LE(cursor + 32);
    const disk = bytes.readUInt16LE(cursor + 34), mode = bytes.readUInt32LE(cursor + 38) >>> 16, local = bytes.readUInt32LE(cursor + 42);
    const next = cursor + 46 + nameLength + extraLength + commentLength;
    if (next > end || !nameLength || compressed === 0xffffffff || expanded === 0xffffffff || local === 0xffffffff || disk) fail('entrée ZIP non prise en charge.');
    let name: string;
    try { name = utf8.decode(bytes.subarray(cursor + 46, cursor + 46 + nameLength)); } catch { fail('nom de fichier non UTF-8.'); }
    if (name!.includes('\\') || name!.startsWith('/') || name!.includes(':') || name!.includes('\0') || name!.split('/').some(part => part === '..' || part === '.') || name!.split('/').slice(0, -1).some(part => !part)) fail('chemin dangereux dans l’archive.');
    if (entries.has(name!)) fail('entrées ZIP dupliquées.');
    if ((mode & 0xf000) === 0xa000 || (mode & 0xf000) === 0x6000 || (mode & 0xf000) === 0x1000) fail('liens et fichiers spéciaux interdits.');
    if ((flags & 1) || (method !== 0 && method !== 8)) fail('archive chiffrée ou compression non prise en charge.');
    total += expanded;
    if (total > MAX_EXPANDED || local + 30 > directory || bytes.readUInt32LE(local) !== 0x04034b50) fail('archive trop volumineuse ou entrée invalide.');
    const localName = bytes.readUInt16LE(local + 26), localExtra = bytes.readUInt16LE(local + 28), start = local + 30 + localName + localExtra, finish = start + compressed;
    if (finish > directory || bytes.readUInt16LE(local + 8) !== method || bytes.readUInt16LE(local + 6) !== flags || localName !== nameLength || !bytes.subarray(local + 30, local + 30 + localName).equals(bytes.subarray(cursor + 46, cursor + 46 + nameLength))) fail('en-tête ZIP incohérent.');
    if (ranges.some(([a, b]) => local < b && finish > a)) fail('entrées ZIP superposées.');
    ranges.push([local, finish]);
    let content: Buffer;
    try { content = method === 0 ? Buffer.from(bytes.subarray(start, finish)) : inflateRawSync(bytes.subarray(start, finish), { maxOutputLength: Math.min(MAX_EXPANDED, expanded + 1) }); } catch { fail('compression invalide ou limite dépassée.'); }
    if (content!.length !== expanded || scoreCrc32(content!) !== crc) fail('entrée ZIP corrompue.');
    if (name!.endsWith('/') && content!.length) fail('répertoire ZIP invalide.');
    entries.set(name!, content!);
    cursor = next;
  }
  if (cursor !== end) fail('répertoire ZIP incohérent.');
  return entries;
}

const crcTable = Array.from({ length: 256 }, (_, index) => {
  let value = index;
  for (let bit = 0; bit < 8; bit++) value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
  return value >>> 0;
});
export function scoreCrc32(bytes: Buffer): number { let value = 0xffffffff; for (const byte of bytes) value = (value >>> 8) ^ crcTable[(value ^ byte) & 255]!; return (value ^ 0xffffffff) >>> 0; }

/** Structural XML validation without evaluating entities, DTDs, or external resources. */
export function scoreXmlRoot(bytes: Buffer): string {
  let text: string;
  try { text = utf8.decode(bytes); } catch { fail('XML non UTF-8.'); }
  text = text!.replace(/^\uFEFF/, '');
  if (/<!DOCTYPE|<!ENTITY/i.test(text) || /[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(text)) fail('DTD, entités externes et caractères de contrôle interdits.');
  const stack: string[] = [];
  let root = '', position = 0, closed = false, nodes = 0;
  const name = '[A-Za-z_][A-Za-z0-9_.:-]*';
  const startPattern = new RegExp(`^<(${name})((?:\\s+${name}\\s*=\\s*(?:"[^"<]*"|'[^'<]*'))*)\\s*(/?)>$`);
  while (position < text.length) {
    if (text.startsWith('<!--', position)) { const end = text.indexOf('-->', position + 4); if (end < 0 || text.slice(position + 4, end).includes('--')) fail('commentaire XML invalide.'); position = end + 3; continue; }
    if (text.startsWith('<?', position)) { const end = text.indexOf('?>', position + 2); if (end < 0) fail('instruction XML invalide.'); position = end + 2; continue; }
    if (text.startsWith('<![CDATA[', position)) { const end = text.indexOf(']]>', position + 9); if (end < 0 || !stack.length) fail('CDATA invalide.'); position = end + 3; continue; }
    if (text[position] !== '<') {
      const next = text.indexOf('<', position), end = next < 0 ? text.length : next, content = text.slice(position, end);
      if ((!stack.length && content.trim()) || content.includes(']]>') || /&(?!(?:amp|lt|gt|apos|quot|#\d+|#x[\da-fA-F]+);)/.test(content)) fail('contenu XML invalide.');
      position = end; continue;
    }
    let end = position + 1, quote = '';
    for (; end < text.length; end++) { const char = text[end]!; if (quote) { if (char === quote) quote = ''; } else if (char === '"' || char === "'") quote = char; else if (char === '>') break; }
    if (end >= text.length) fail('balise XML tronquée.');
    const token = text.slice(position, end + 1);
    if (token.startsWith('</')) {
      const match = token.match(new RegExp(`^</(${name})\\s*>$`));
      if (!match || stack.pop() !== match[1]) fail('balises XML non appariées.');
      if (!stack.length) closed = true;
    } else {
      const match = token.match(startPattern);
      if (!match || closed || ++nodes > 1000000 || stack.length >= 256) fail('structure XML invalide ou trop complexe.');
      const attributes = Array.from(match![2]!.matchAll(new RegExp(`\\s+(${name})\\s*=\\s*(?:"[^"<]*"|'[^'<]*')`, 'g')), item => item[1]);
      if (new Set(attributes).size !== attributes.length || /&(?!(?:amp|lt|gt|apos|quot|#\d+|#x[\da-fA-F]+);)/.test(match![2]!)) fail('attribut XML invalide.');
      if (!root) root = match![1]!;
      if (match![3] !== '/') stack.push(match![1]!); else if (!stack.length) closed = true;
    }
    position = end + 1;
  }
  if (!root || stack.length || !closed) fail('document XML incomplet.');
  return root;
}
