import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { run, original, local, config, locked } from '../build/mcp/workspace.js';
import { score, parse } from '../build/mcp/score.js';
const dir = fs.mkdtempSync(join(tmpdir(), 'mcp-muse-'));
const signal = new AbortController().signal;
test('archive abîmée, XML externe, traversée', () => {
  assert.throws(() => score(Buffer.from('zip invalide')));
  assert.throws(() => parse('<!DOCTYPE x [<!ENTITY x SYSTEM "file:///xyz">]><x>&x;</x>'));
  assert.throws(() => original(join(dir, 'x.mscz')));
  assert.throws(() => local('../autre'));
});
test('exécutable absent, plantage, délai et annulation', async () => {
  await assert.rejects(run(dir, [], signal, join(dir, 'absent.exe')), /exécuté/);
  await assert.rejects(run(dir, ['-e', 'process.exit(139)'], signal, process.execPath), /139/);
  await assert.rejects(run(dir, ['-e', 'setTimeout(()=>{},5000)'], signal, process.execPath, 50), /Délai/);
  await assert.rejects(run(dir, [], AbortSignal.abort(), process.execPath));
});
test('disque indisponible', async () => {
  const old = config.travail;
  try {
    config.travail = join(dir, 'fichier');
    fs.writeFileSync(config.travail, 'test');
    await assert.rejects(
      locked(signal, async () => assert.fail()),
      /EEXIST|ENOTDIR/,
    );
  } finally {
    config.travail = old;
  }
});
