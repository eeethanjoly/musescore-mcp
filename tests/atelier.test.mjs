import test from 'node:test';
import fs from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { randomUUID } from 'node:crypto';
import assert from 'node:assert/strict';
import { validateConfig, validateJournal, clientError } from '../build/mcp/guard.js';
import { locked, config, hash, commit, state, version, history } from '../build/mcp/workspace.js';
import { compact, preview, branch, recent, backup, recoverCopy } from '../build/mcp/atelier.js';
import { exportFiles } from '../build/mcp/media.js';
import { edit } from '../build/mcp/edit.js';
const root = fs.mkdtempSync(join(tmpdir(), 'exercice-atelier-')),
  signal = new AbortController().signal;
config.travail = root;
config.lecture = [root];
const data = fs.readFileSync(
  new URL('../examples/simple.mscz', import.meta.url),
);
const original = join(root, 'ex.mscz');
fs.writeFileSync(original, data);
function create() {
  const id = randomUUID(),
    s = { id, original, empreinte: hash(data), relecture: false, versions: [] };
  commit(s, data, 'Import', 1);
  return id;
}
test('Réglages, erreurs, ouverture des anciens journaux', () => {
  assert.throws(() => validateConfig({ ...config, travail: 'relatif' }), /travail/);
  assert.throws(() => validateConfig({ ...config, delai: Infinity }), /delai/);
  const v = validateConfig({ musescore: config.musescore, lecture: [root], travail: root, delai: 360000 });
  assert.equal(v.instruments, '');
  const s = state(create());
  delete s.schema;
  delete s.versions[0].parent;
  assert.equal(validateJournal(s).versions.length, 1);
  s.versions[0].source = 1;
  assert.throws(() => validateJournal(s), /Journal/);
  assert.doesNotMatch(clientError(Object.assign(Error('chemin-prive'), { code: 'ENOENT' })), /prive/);
});
test('Simulation sans écriture, conflit, découverte et notes compactes', () => {
  const id = create();
  const ops = [{ type: 'transposer', valeur: 12 }];
  const p = preview(id, ops, 1);
  assert.equal(p.confirmationRequise, true);
  assert.equal(history(id).version, 1);
  assert.equal(preview(id, ops, 1).validation, p.validation);
  assert.throws(() => preview(id, ops, 2), /VERSION/);
  assert.ok(recent().copies.find((x) => x.id === id));
  const rows = compact(data, 1, 1, 0);
  assert.ok(rows.evenements[0].notes[0].nom);
  assert.equal(rows.evenements[0].mesure, 1);
});
test('Restauration isolée, état source identique, altération détectée', async () => {
  const id = create();
  const { sauvegarde } = await locked(signal, async () => backup(id));
  const out = await locked(signal, async () => recoverCopy(sauvegarde));
  assert.notEqual(out.id, id);
  assert.deepEqual(version(state(out.id)), data);
  fs.writeFileSync(join(root, 'Sauvegardes', sauvegarde, hash(data) + '.mscz'), 'erreur simulée');
  await assert.rejects(
    locked(signal, async () => recoverCopy(sauvegarde)),
    /Sauvegarde/,
  );
  assert.deepEqual(version(state(id)), data);
});
test('Branche, sélection de mesures et validation périmée', async () => {
  const id = create(),
    fichier = join(root, 'copie.mscz');
  fs.writeFileSync(fichier, edit(data, [{ type: 'titre', valeur: 'Nouveau titre' }]));
  const a = { versionParent: 1, versionAttendue: 1, nom: 'Autre', mesures: [1], fichier };
  const p = await branch(id, a, signal);
  assert.equal(p.simulation, true);
  fs.writeFileSync(fichier, data);
  await assert.rejects(branch(id, { ...a, validation: p.validation }, signal), /Relecture modifiée/);
});
test('Bilan d’export progressif avec résultat partiel et fichiers relatifs', async () => {
  const id = create();
  const r = await locked(signal, () => exportFiles(id, ['mscz', 'inconnu'], signal));
  const report = JSON.parse(fs.readFileSync(r.bilan, 'utf8'));
  assert.deepEqual(
    report.formats.map((f) => f.statut),
    ['réussi', 'échoué'],
  );
  assert.equal(report.formats[0].fichiers[0].sha256, hash(data));
  assert.equal(report.formats[0].fichiers[0].nom, 'mscz/partition.mscz');
});

test('La liste signale un journal illisible sans révéler son contenu', () => {
  const id = create();
  const before = recent();
  fs.writeFileSync(join(root, id, 'suivi.json'), '{contenu confidentiel');
  const after = recent();
  assert.equal(after.illisibles, before.illisibles + 1);
  assert.match(after.avertissement, /lecture seule/);
  assert.ok(!JSON.stringify(after).includes('confidentiel'));
  assert.ok(!after.copies.some((x) => x.id === id));
});
