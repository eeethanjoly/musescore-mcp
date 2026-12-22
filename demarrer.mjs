import { fileURLToPath } from 'node:url';
import { join, dirname, resolve, isAbsolute } from 'node:path';
import fs from 'node:fs';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
const root = dirname(fileURLToPath(import.meta.url)),
  file = join(root, 'reglages.json');
const [exe, base] = process.argv.slice(2);
if (!fs.existsSync(file)) {
  if (
    !exe ||
    !base ||
    !isAbsolute(exe) ||
    !isAbsolute(base) ||
    !fs.statSync(exe).isFile() ||
    !/^MuseScore4\.exe$/i.test(exe.split(/[\\/]/).at(-1))
  )
    throw Error('Indiquer MuseScore4.exe et un dossier personnel absolu.');
  const entree = join(base, 'Entrees'),
    travail = join(base, 'Copies');
  for (const d of [entree, travail]) fs.mkdirSync(d, { recursive: true });
  fs.writeFileSync(
    file,
    JSON.stringify(
      { musescore: exe, lecture: [entree], travail, instruments: '', audiveris: '', delai: 360000 },
      null,
      2,
    ),
    { flag: 'wx' },
  );
}
const server = join(root, 'build/mcp/server.js');
const c = new Client({ name: 'premier-essai', version: '1' });
try {
  await c.connect(new StdioClientTransport({ command: process.execPath, args: [server] }));
  const tools = (await c.listTools()).tools;
  const call = async (name, args = {}) => {
    const r = await c.callTool({ name, arguments: args }, undefined, { timeout: 360000 });
    if (r.isError) throw Error(r.content[0].text);
    return JSON.parse(r.content[0].text);
  };
  const d = await call('diagnostic');
  if (!d.present || !d.version) throw Error('MuseScore indisponible. Vérifier le chemin.');
  if (
    tools.length !== 17 ||
    d.revision !== JSON.parse(fs.readFileSync(join(root, 'build/revision.json'), 'utf8')).revision
  )
    throw Error('Reconstruire le connecteur ou réextraire le paquet');
  console.log('Serveur actif', root, 'données', d.travail);
  console.log(d.version, d.revision, tools.length, 'outils', tools.map((t) => t.name).join(' '));
  if (process.argv.includes('--exercice')) {
    const example = join(d.lecture[0], 'Exercice-' + Date.now() + '.mscz');
    fs.copyFileSync(
      resolve(root, 'examples/simple.mscz'),
      example,
      fs.constants.COPYFILE_EXCL,
    );
    const { id } = await call('importer', { fichier: example });
    const info = await call('lire', { id });
    const out = await call('exporter', { id, formats: ['mscz'] });
    if (info.notes !== 96 || out.resultats[0].statut !== 'réussi') throw Error('Vérifier l’exercice');
    console.log('Import, lecture et export de 96 notes réussis');
  }
  const command = process.execPath.replaceAll('\\', '/'),
    arg = server.replaceAll('\\', '/');
  console.log(
    '[mcp_servers.musescore]\ncommand = ' +
      JSON.stringify(command) +
      '\nargs = ' +
      JSON.stringify([arg]) +
      '\ntool_timeout_sec = 1800',
  );
  console.log(
    JSON.stringify({ mcpServers: { musescore: { command, args: [arg], type: 'stdio' } } }, null, 2),
  );
} finally {
  await c.close();
}
