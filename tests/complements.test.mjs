import test from 'node:test';
import fs from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import assert from 'node:assert/strict';
import { config, importer, local, hash, verify } from '../build/mcp/workspace.js';
import { separate } from '../build/mcp/media.js';
import { score, summary } from '../build/mcp/score.js';
import { edit } from '../build/mcp/edit.js';
test('Audiveris absent, original PDF intact, dossier de travail vide', async () => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'omr-')),
    file = join(dir, 'essai.pdf');
  const settings = { ...config };
  try {
    Object.assign(config, { lecture: [dir], travail: dir, audiveris: join(dir, 'absent.exe') });
    fs.writeFileSync(file, '%PDF-1.6');
    await assert.rejects(importer(file, new AbortController().signal), /Audiveris absent/);
    assert.deepEqual(fs.readdirSync(dir), ['essai.pdf']);
    assert.equal(fs.readFileSync(file, 'utf8'), '%PDF-1.6');
    const w = {
      id: 'essai',
      original: file,
      empreinte: hash(fs.readFileSync(file)),
      ouvertures: [{ fichier: 'ouverte.mscz', sha256: 'inconnue' }],
    };
    fs.mkdirSync(local('essai'));
    fs.writeFileSync(local('essai', 'ouverte.mscz'), 'modifiée');
    assert.throws(() => verify(w), /Conflit/);
  } finally {
    Object.assign(config, settings);
  }
});
test('Parties indépendantes, notes flûte et paroles du piano', (ctx) => {
  const path = new URL('../examples/simple.mscz', import.meta.url);
  if (!fs.existsSync(path)) return ctx.skip('Corpus absent');
  const b = edit(fs.readFileSync(path), [
    { type: 'paroles', mesure: 1, portee: 1, voix: 1, temps: 1, valeur: 'La' },
    { type: 'ajouter_instrument', valeur: 'flute' },
    { type: 'note', mesure: 1, portee: 3, voix: 1, temps: 1, hauteur: 72 },
  ]);
  const a = score(separate(b, 0)),
    f = score(separate(b, 1));
  assert.equal(summary(a).portees, 2);
  assert.equal(summary(f).portees, 1);
  assert.equal(summary(f).notes, 1);
  assert.equal(a.body.getElementsByTagName('Lyrics').length, 1);
  assert.equal(f.body.getElementsByTagName('Lyrics').length, 0);
  assert.throws(() => separate(b, 2));
});
