import test from 'node:test';
import fs from 'node:fs';
import { join, dirname, basename } from 'node:path';
import { tmpdir } from 'node:os';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import assert from 'node:assert/strict';
import { config, diagnostic, locked, temp, convert } from '../build/mcp/workspace.js';
import { savePreviews } from '../build/mcp/inspect.js';

const signal = new AbortController().signal;
function isolated(t) {
  const prior = { ...config },
    root = fs.mkdtempSync(join(tmpdir(), 'muse-reprise-'));
  config.travail = root;
  t.after(() => {
    for (const key of Object.keys(config)) if (!Object.hasOwn(prior, key)) delete config[key];
    Object.assign(config, prior);
    assert.equal(dirname(fs.realpathSync.native(root)), fs.realpathSync.native(tmpdir()));
    assert.match(basename(root), /^muse-reprise-[A-Za-z0-9]{6}$/);
    fs.rmSync(root, { recursive: true, maxRetries: 3 });
  });
  return root;
}
function clean(root) {
  assert.deepEqual(
    fs.readdirSync(root).filter((n) => n === '.occupe' || n.startsWith('.mcp-travail-')),
    [],
  );
}
test('Diagnostic limité, y compris si un réglage privé apparaît', async (t) => {
  const root = isolated(t);
  Object.assign(config, {
    musescore: join(root, 'absent.exe'),
    instruments: join(root, 'dossier-prive'),
    audiveris: join(root, 'programme-prive.exe'),
    clePrivee: 'ne-pas-transmettre',
    autre: { value: 'ne-pas-transmettre' },
  });
  const d = await diagnostic(signal);
  assert.equal(d.present, false);
  assert.deepEqual(
    Object.keys(d).sort(),
    [
      'revision',
      'musescore',
      'lecture',
      'travail',
      'delai',
      'present',
      'version',
      'pdf',
      'basic',
      'banques',
      'son',
    ].sort(),
  );
  assert.doesNotMatch(JSON.stringify(d), /ne-pas-transmettre|dossier-prive|programme-prive/);
});
test('Fin normale, échec et annulation nettoient seulement le travail courant', async (t) => {
  const root = isolated(t),
    old = join(root, 'essai-ABC123');
  fs.mkdirSync(old);
  fs.writeFileSync(join(old, 'temoin'), 'préservé');
  let first;
  const image = await locked(signal, async () => {
    first = temp();
    const page = join(first, 'page-1.png');
    fs.writeFileSync(page, 'pixels');
    const saved = savePreviews('id', [page])[0];
    assert.equal(savePreviews('id', [page])[0], saved);
    return saved;
  });
  assert.equal(fs.existsSync(first), false);
  assert.equal(fs.readFileSync(image, 'utf8'), 'pixels');
  assert.throws(() => temp(), /hors opération/);
  config.musescore = join(root, 'inexistant.exe');
  await assert.rejects(
    locked(signal, () => convert(Buffer.from('copie'), 'pdf', signal)),
    /exécuté/,
  );
  const ctrl = new AbortController();
  await assert.rejects(
    locked(ctrl.signal, async () => {
      fs.writeFileSync(join(temp(), 'sortie.wav'), 'abc');
      ctrl.abort();
      ctrl.signal.throwIfAborted();
    }),
    { name: 'AbortError' },
  );
  clean(root);
  assert.equal(fs.readFileSync(join(old, 'temoin'), 'utf8'), 'préservé');
  assert.equal(fs.readdirSync(join(root, 'id', 'Apercus')).length, 1);
});
test('Une annulation en file ne déverrouille pas le propriétaire', async (t) => {
  const root = isolated(t);
  await locked(signal, async () => {
    const path = join(root, '.occupe'),
      stamp = fs.readFileSync(path);
    await assert.rejects(
      locked(AbortSignal.timeout(250), async () => assert.fail()),
      { name: 'AbortError' },
    );
    assert.deepEqual(fs.readFileSync(path), stamp);
  });
  clean(root);
});
test(
  'Arrêt brutal dans un autre processus, reprise exclusive et suppression des restes',
  { timeout: 60000 },
  async (t) => {
    const root = isolated(t);
    const code = `
 import {locked,config,temp} from '${new URL('../build/mcp/workspace.js', import.meta.url).href}'
 import fs from 'node:fs'
 import {join} from 'node:path'
 config.travail=process.argv[1]
 await locked(new AbortController().signal,async()=>{
 const path=join(temp(),'interrompu.wav')
 fs.writeFileSync(path,'rendu incomplet')
 process.send(path)
 await new Promise(()=>setInterval(()=>{},10000))
 })
 `;
    const child = spawn(process.execPath, ['--input-type=module', '-e', code, root], {
      windowsHide: true,
      stdio: ['ignore', 'ignore', 'inherit', 'ipc'],
    });
    const exited = once(child, 'exit');
    t.after(() => {
      if (child.exitCode === null && child.signalCode === null) child.kill();
    });
    const path = await Promise.race([
      once(child, 'message').then((a) => a[0]),
      exited.then(() => {
        throw Error('Échec du processus témoin');
      }),
    ]);
    assert.equal(fs.existsSync(path), true);
    await assert.rejects(
      locked(AbortSignal.timeout(300), async () => assert.fail()),
      { name: 'AbortError' },
    );
    child.kill('SIGKILL');
    await exited;
    assert.equal(fs.existsSync(path), true);
    let n = 0;
    await Promise.all(
      [1, 2].map(() =>
        locked(AbortSignal.timeout(6000), async () => {
          assert.equal(++n, 1);
          assert.equal(fs.existsSync(path), false);
          await new Promise((r) => setTimeout(r, 80));
          n--;
        }),
      ),
    );
    clean(root);
    // L’ancien format ne contient que le PID.
    fs.writeFileSync(join(root, '.occupe'), String(child.pid));
    await locked(AbortSignal.timeout(3000), async () => {});
    clean(root);
  },
);
test('Le verrou PID d’un ancien client actif et les marqueurs étrangers restent intacts', async (t) => {
  const root = isolated(t),
    lock = join(root, '.occupe');
  fs.writeFileSync(lock, String(process.pid));
  await assert.rejects(
    locked(AbortSignal.timeout(200), async () => assert.fail()),
    { name: 'AbortError' },
  );
  assert.equal(fs.readFileSync(lock, 'utf8'), String(process.pid));
  const forged = JSON.stringify({ protocol: 'mcp-score-1', token: '../Entrees' });
  fs.writeFileSync(lock, forged);
  await assert.rejects(
    locked(signal, async () => assert.fail()),
    /Verrou inconnu/,
  );
  assert.equal(fs.readFileSync(lock, 'utf8'), forged);
  fs.writeFileSync(lock, 'privé');
  await assert.rejects(
    locked(signal, async () => assert.fail()),
    { message: 'Verrou illisible, reprise refusée' },
  );
  assert.equal(fs.readFileSync(lock, 'utf8'), 'privé');
  fs.writeFileSync(lock, '');
  fs.utimesSync(lock, new Date(0), new Date(0));
  await assert.rejects(
    locked(signal, async () => assert.fail()),
    /Verrou vide/,
  );
  assert.equal(fs.statSync(lock).size, 0);
});
test('Reprise après interruption entre la suppression du marqueur privé et celle du verrou', async (t) => {
  const root = isolated(t),
    token = 'f1d24061-f3fc-4ed0-8461-b77ef0f48afa';
  const empty = join(root, '.mcp-travail-' + token);
  fs.mkdirSync(empty);
  fs.writeFileSync(
    join(root, '.occupe'),
    JSON.stringify({ protocol: 'mcp-score-1', token, pid: process.pid }),
  );
  await locked(AbortSignal.timeout(2000), async () => {
    temp();
  });
  assert.equal(fs.existsSync(join(root, '.occupe')), false);
  assert.deepEqual(fs.readdirSync(empty), []);
});
