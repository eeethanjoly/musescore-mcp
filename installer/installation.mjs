// Édition de partage. Aucune lecture des paramètres du poste de développement.
import fs from 'node:fs';
import { join, dirname, resolve, isAbsolute, basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync, spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { createInterface } from 'node:readline';
function ecrireJson(path, data) {
  const prior = fs.existsSync(path) ? fs.readFileSync(path) : null;
  replace(path, Buffer.from(JSON.stringify(data, null, 2) + '\n'), prior);
}
const root = dirname(fileURLToPath(import.meta.url)),
  env = process.env;
const edition = '1.2.0',
  name = 'musescore';
const expected = '__PAYLOAD__',
  runtime = '__NODE__',
  listDigest = '__MANIFEST__';
const read = (p) => fs.readFileSync(p, 'utf8').replace(/^\uFEFF/, '');
const digest = (p) => createHash('sha256').update(fs.readFileSync(p)).digest('hex');
const exists = (p) => fs.existsSync(p);
function requireThat(ok, message) {
  if (!ok) throw Error(message);
}
function folder(p) {
  requireThat(
    p && isAbsolute(p) && /^[A-Za-z]:[\\/]/.test(p),
    'Choisissez un dossier local avec une lettre de lecteur.',
  );
  return resolve(p);
}
const home = folder(env.USERPROFILE),
  local = folder(env.LOCALAPPDATA);
const parent = join(local, 'MuseScoreMCP'),
  install = join(parent, edition),
  data = join(home, 'MuseScore MCP');
const input = join(data, 'Entrees'),
  copies = join(data, 'Copies');
const pkg = install,
  settings = join(pkg, 'reglages.json');
const command = join(install, 'node.exe').replaceAll('\\', '/'),
  args = [join(pkg, 'build/mcp/server.js').replaceAll('\\', '/')];
const servers = {
  Codex: join(folder(env.CODEX_HOME || join(home, '.codex')), 'config.toml'),
  Claude: env.CLAUDE_CONFIG_DIR
    ? join(folder(env.CLAUDE_CONFIG_DIR), '.claude.json')
    : join(home, '.claude.json'),
};
const clients = { 1: ['Codex', 'Claude'], 2: ['Codex'], 3: ['Claude'] };
const intro = '# >>> MuseScore MCP 1.2.0',
  end = '# <<< MuseScore MCP 1.2.0';
const toml = [
  intro,
  '[mcp_servers.musescore]',
  'command = ' + JSON.stringify(command),
  'args = ' + JSON.stringify(args),
  'tool_timeout_sec = 1800',
  end,
].join('\n');
const claude = { type: 'stdio', command, args };
function regular(p) {
  const s = fs.lstatSync(p);
  requireThat(s.isFile() && !s.isSymbolicLink() && s.nlink === 1, 'Fichier partagé ou lien refusé : ' + p);
}
function safeDir(p) {
  if (exists(p))
    requireThat(
      fs.lstatSync(p).isDirectory() && !fs.lstatSync(p).isSymbolicLink(),
      'Dossier non standard : ' + p,
    );
}
function codex(raw, remove) {
  const s = raw.replace(/^\uFEFF/, '');
  const nl = s.includes('\r\n') ? '\r\n' : '\n',
    block = toml.replaceAll('\n', nl);
  const i = s.indexOf(block);
  const ok =
    i >= 0 &&
    (i === 0 || s[i - 1] === '\n') &&
    s.indexOf(block, i + 1) === -1 &&
    /^(?:\r?\n|$)/.test(s.slice(i + block.length));
  if (ok) {
    if (!remove) return raw;
    const tail = s.slice(i + block.length);
    requireThat(
      !tail
        .split(/\r?\n/)
        .map((x) => x.trim())
        .find((x) => x && !x.startsWith('#'))
        ?.match(/^[^\[]/),
      'La section Codex a été personnalisée. Retrait automatique arrêté.',
    );
    return raw.replace(block + (tail.startsWith(nl) ? nl : ''), '');
  }
  const conflict =
    /(?:^|\n)\s*(?:\[\[?\s*["']?mcp_servers["']?\s*\.\s*["']?musescore["']?\s*(?:\.|\])|["']?mcp_servers["']?\s*(?:=|\.\s*["']?musescore["']?\s*[.=]))/i;
  if (remove) {
    requireThat(
      !s.includes(intro) && !s.includes(args[0]),
      'La section Codex a été modifiée. Conservez-la ou retirez-la manuellement.',
    );
    return raw;
  }
  requireThat(
    !s.includes(intro) && !conflict.test(s) && !/(?:^|\n)\s*["']?musescore["']?\s*[.=]/i.test(s),
    'Codex contient déjà une configuration MuseScore ou une table MCP intégrée. Aucun remplacement.',
  );
  requireThat(
    !s.includes('"""') && !s.includes("'''") && !/^\s*\[.*\\[uU]/m.test(s),
    'Configuration TOML complexe. Installation automatique interrompue pour protéger ce profil.',
  );
  return raw + (s.length && !s.endsWith('\n') ? nl : '') + block + nl;
}
function jsonConfig(raw, remove) {
  let config;
  try {
    config = JSON.parse(raw.replace(/^\uFEFF/, '') || '{}', (k, v, ctx) =>
      typeof v === 'number' && !Number.isSafeInteger(v) ? JSON.rawJSON(ctx.source) : v,
    );
  } catch {
    throw Error('Le fichier de Claude Code ne contient pas de JSON valide. Aucun remplacement.');
  }
  if (raw.trim()) {
    const tokenCount = (s) => (s.match(/"(?:\\.|[^"\\])*"\s*:/g) || []).length;
    requireThat(
      tokenCount(raw) === tokenCount(JSON.stringify(config)),
      'Clés JSON en double. Vérifiez le profil Claude Code.',
    );
  }
  const obj = (x) => x && typeof x === 'object' && !Array.isArray(x);
  requireThat(
    obj(config) && (!Object.hasOwn(config, 'mcpServers') || obj(config.mcpServers)),
    'Structure de configuration Claude Code inattendue.',
  );
  const servers = config.mcpServers ?? {};
  if (Object.hasOwn(servers, name)) {
    requireThat(
      isDeepStrictEqual(servers[name], claude),
      'Une autre entrée MuseScore existe dans Claude Code. Elle est conservée.',
    );
    if (!remove) return raw;
    delete servers[name];
  } else {
    if (remove) return raw;
    servers[name] = claude;
    config.mcpServers = servers;
  }
  return JSON.stringify(config, null, 2) + '\n';
}
function plan(client, remove = false) {
  const path = servers[client];
  safeDir(dirname(path));
  const has = exists(path);
  if (has) regular(path);
  const before = has ? fs.readFileSync(path) : null,
    raw = before?.toString('utf8') ?? '';
  requireThat(!has || Buffer.from(raw).equals(before), 'Encodage du profil non pris en charge.');
  const text = (client === 'Claude' ? jsonConfig : codex)(raw, remove);
  return { client, path, before, after: Buffer.from(text), change: raw !== text };
}
function writeNew(p, b) {
  fs.writeFileSync(p, b, { flag: 'wx', mode: 0o600 });
}
function replace(p, b, prior) {
  const tmp = p + '.musescore-' + randomUUID() + '.tmp';
  writeNew(tmp, b);
  try {
    requireThat(
      prior ? exists(p) && fs.readFileSync(p).equals(prior) : !exists(p),
      'Le profil a changé pendant le contrôle. Fermez les clients et recommencez.',
    );
    fs.renameSync(tmp, p);
  } finally {
    if (exists(tmp)) fs.unlinkSync(tmp);
  }
}
function apply(plans, remove) {
  const done = [];
  try {
    for (const p of plans.filter((x) => x.change)) {
      fs.mkdirSync(dirname(p.path), { recursive: true });
      if (p.before) {
        const backup = p.path + '.avant-musescore-' + Date.now() + '.bak';
        writeNew(backup, p.before);
        console.log('Sauvegarde privée : ' + backup);
      }
      replace(p.path, p.after, p.before);
      done.push(p);
      requireThat(!plan(p.client, remove).change, 'Vérification du profil impossible.');
    }
  } catch (e) {
    for (const p of done.reverse()) {
      if (!fs.readFileSync(p.path).equals(p.after)) {
        console.error('Profil modifié entre-temps. Vérifiez la sauvegarde : ' + p.path);
        continue;
      }
      if (p.before) replace(p.path, p.before, p.after);
      else fs.unlinkSync(p.path);
    }
    throw e;
  }
}
const rl = createInterface({ input: process.stdin, output: process.stdout, crlfDelay: Infinity });
const iterator = rl[Symbol.asyncIterator]();
async function ask(q) {
  process.stdout.write(q + ' ');
  const { done, value } = await iterator.next();
  return done ? '' : value.trim();
}
async function locate(previous) {
  const candidates = [
    previous,
    ...[env.ProgramW6432, env.ProgramFiles, join(local, 'Programs')]
      .filter(Boolean)
      .map((d) => join(d, 'MuseScore 4', 'bin', 'MuseScore4.exe')),
  ];
  let exe = candidates.find((p) => p && exists(p) && fs.statSync(p).isFile());
  if (!exe) {
    console.log('MuseScore Studio 4 introuvable. Ouvrez son dossier bin dans l’Explorateur.');
    exe = (await ask('Déposez MuseScore4.exe ici ou collez son chemin, puis Entrée :')).replace(/^"|"$/g, '');
  }
  requireThat(
    exe &&
      isAbsolute(exe) &&
      basename(exe).toLowerCase() === 'musescore4.exe' &&
      exists(exe) &&
      fs.statSync(exe).isFile(),
    'MuseScore4.exe est requis. Consultez le guide et relancez Installer.exe.',
  );
  return folder(exe);
}
const payload = join(root, 'programme.zip'),
  manifest = join(root, 'fichiers.json');
function verifyTree(dir, files, installed) {
  const seen = new Set();
  function visit(p, prefix) {
    for (const entry of fs.readdirSync(p, { withFileTypes: true })) {
      const f = join(p, entry.name),
        key = prefix + entry.name;
      requireThat(!entry.isSymbolicLink(), 'Lien inattendu. Installation arrêtée.');
      if (entry.isDirectory()) {
        visit(f, key + '/');
        continue;
      }
      regular(f);
      if (installed && key === 'reglages.json') continue;
      const check = key === 'node.exe' ? runtime : files[key];
      requireThat(check && digest(f) === check, 'Fichier absent de l’inventaire ou modifié : ' + key);
      seen.add(key);
    }
  }
  visit(dir, '');
  requireThat(
    seen.has('node.exe') && Object.keys(files).every((k) => seen.has(k)),
    'Programme incomplet. Réextrayez l’archive originale.',
  );
}
function checkPackage() {
  requireThat(
    process.platform === 'win32' && process.arch === 'x64' && process.version === 'v24.20.0',
    'Cette édition exige le moteur fourni pour Windows x64.',
  );
  requireThat(
    digest(process.execPath) === runtime && digest(manifest) === listDigest && digest(payload) === expected,
    'Paquet altéré ou incomplet. Téléchargez de nouveau Installer.exe.',
  );
  return JSON.parse(read(manifest));
}
async function deploy(files) {
  safeDir(parent);
  safeDir(install);
  if (exists(install)) {
    verifyTree(install, files, true);
    return false;
  }
  fs.mkdirSync(parent, { recursive: true });
  const stage = fs.mkdtempSync(join(parent, 'preparation-'));
  try {
    const tar = join(env.SystemRoot, 'System32', 'tar.exe');
    console.log('1/3 · Décompression des fichiers…');
    const child = spawn(tar, ['-xf', payload, '-C', stage], {
      windowsHide: true,
      stdio: 'ignore',
      timeout: 900000,
    });
    let elapsed = 0;
    const timer = setInterval(() => console.log('Décompression en cours · ' + (elapsed += 20) + ' s'), 20000);
    const status = await new Promise((r) => {
      child.once('error', () => r(-1));
      child.once('close', r);
    }).finally(() => clearInterval(timer));
    requireThat(
      status === 0,
      'Décompression impossible. Vérifiez l’espace disque, Windows 10 récent ou 11 et la présence de tar.exe.',
    );
    fs.copyFileSync(process.execPath, join(stage, 'node.exe'), fs.constants.COPYFILE_EXCL);
    console.log('2/3 · Contrôle de l’intégrité du programme…');
    verifyTree(stage, files, false);
    fs.renameSync(stage, install);
  } finally {
    if (exists(stage) && dirname(stage) === parent && basename(stage).startsWith('preparation-'))
      fs.rmSync(stage, { recursive: true, force: true });
  }
  return true;
}
function previousConfig() {
  if (!exists(settings)) return;
  regular(settings);
  const old = JSON.parse(read(settings));
  requireThat(
    isDeepStrictEqual(old.lecture, [input]) && old.travail === copies,
    'Les dossiers de ce connecteur ont été personnalisés. Vos réglages sont conservés.',
  );
  return old;
}
function exercise(full) {
  const r = spawnSync(command, [join(pkg, 'demarrer.mjs'), ...(full ? ['--exercice'] : [])], {
    cwd: pkg,
    encoding: 'utf8',
    timeout: 720000,
    windowsHide: true,
    env: { ...env, NODE_PATH: '', NODE_OPTIONS: '' },
  });
  requireThat(
    r.status === 0 && r.stdout.includes('17 outils') && (!full || r.stdout.includes('96 notes réussis')),
    'Le test de MuseScore a échoué. Fermez MuseScore, vérifiez son installation et relancez le programme. Aucun profil client modifié.',
  );
  console.log(
    'Connexion vérifiée · 17 outils' + (full ? ' · 96 notes importées, lues et réexportées.' : '.'),
  );
}
async function main() {
  console.log('\n  CONNECTEUR MUSESCORE  /  1.2.0  /  WINDOWS x64\n');
  const files = checkPackage();
  console.log('Fermez Codex et Claude Code avant de modifier leurs réglages.\n');
  console.log(
    '  1   Installer pour les deux assistants\n  2   Installer pour Codex\n  3   Installer pour Claude Code\n  4   Vérifier cette installation\n  5   Retirer le connecteur des deux assistants et désinstaller\n  0   Quitter\n',
  );
  const action = await ask('Votre choix :');
  if (!action || action === '0') return;
  requireThat(['1', '2', '3', '4', '5'].includes(action), 'Choix inconnu. Relancez Installer.exe.');
  const remove = action === '5',
    test = action === '4';
  if (test || remove) {
    requireThat(exists(install), 'Cette édition n’est pas installée dans votre profil.');
    safeDir(parent);
    safeDir(install);
    verifyTree(install, files, true);
  }
  if (test) {
    requireThat(previousConfig(), 'Réglages absents. Utilisez le menu d’installation.');
    exercise(false);
    for (const c of clients[1]) {
      try {
        console.log(c + ' : ' + (plan(c, true).change ? 'configuré' : 'non configuré'));
      } catch {
        console.log(c + ' : configuration différente');
      }
    }
    console.log('Partitions : ' + data);
    return;
  }
  const list = remove ? clients[1] : clients[action];
  const plans = list.map((c) => plan(c, remove));
  let exe, old;
  if (!remove) {
    safeDir(parent);
    safeDir(install);
    safeDir(data);
    safeDir(input);
    safeDir(copies);
    
    if (exists(install)) { safeDir(pkg); if (exists(settings)) regular(settings); }
    old = previousConfig();
    exe = await locate(old?.musescore);
    console.log('MuseScore : ' + exe);
  }
  console.log('Programme : ' + install + '\nPartitions (conservées) : ' + data);
  for (const p of plans)
    console.log(
      p.client + ' · ' + (p.change ? (remove ? 'retrait' : 'ajout') : 'sans changement') + ' · ' + p.path,
    );
  console.log('Les profils existants modifiés auront chacun une sauvegarde privée.');
  if (
    (
      await ask('Confirmer ' + (remove ? 'la désinstallation' : 'l’installation') + ' ? [O/N]')
    ).toLowerCase() !== 'o'
  ) {
    console.log('Annulé.');
    return;
  }
  if (remove) {
    apply(plans, true);
    verifyTree(install, files, true);
    requireThat(dirname(install) === parent && basename(install) === edition, 'Chemin inattendu.');
    try {
      fs.rmSync(install, { recursive: true });
    } catch {
      throw Error(
        'Connecteur retiré des profils. Fermez les clients et supprimez uniquement le dossier programme indiqué ci-dessus.',
      );
    }
    console.log('Désinstallation terminée. Vos partitions et les sauvegardes sont conservées.');
    return;
  }
  console.log('Préparation et vérification. Patientez quelques minutes…');
  await deploy(files);
  for (const d of [input, copies]) fs.mkdirSync(d, { recursive: true });
  const config = {
    musescore: exe,
    lecture: [input],
    travail: copies,
    instruments: '',
    audiveris: '',
    delai: 360000,
  };
  const changed = !old || old.musescore !== exe;
  if (changed) ecrireJson(settings, old ? { ...old, musescore: exe } : config);
  console.log('3/3 · Essai réel de MuseScore avec une partition de 96 notes…');
  try {
    exercise(true);
  } catch (e) {
    if (changed) {
      if (old) ecrireJson(settings, old);
      else fs.unlinkSync(settings);
    }
    throw e;
  }
  apply(plans, false);
  console.log('\nInstallation terminée. Relancez ' + list.join(' et ') + '.');
  console.log(
    'Dans une nouvelle conversation, demandez :\n« Lance le diagnostic du connecteur MuseScore et indique le dossier autorisé. »',
  );
  console.log(
    'Déposez un double de vos partitions dans :\n' +
      input +
      '\nConservez Installer.exe pour vérifier ou désinstaller le programme.',
  );
}
try {
  await main();
} catch (e) {
  console.error(
    '\n' +
      (e.code
        ? 'Opération interrompue (' + e.code + '). Vérifiez les droits, les fichiers extraits et le guide.'
        : e.message),
  );
  process.exitCode = 1;
} finally {
  rl.close();
}
