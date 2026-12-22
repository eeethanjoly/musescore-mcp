import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { randomUUID } from 'node:crypto';
import {
  config,
  commit,
  history,
  restore,
  hash,
  version,
  state,
  parentVersion,
} from '../build/mcp/workspace.js';
import { edit } from '../build/mcp/edit.js';
test('Ancien journal, puis historique à deux annulations et nouvelle branche', () => {
  const old = [{}, {}, {}, { source: 2 }];
  assert.equal(parentVersion(old), 1);
  const root = fs.mkdtempSync(join(tmpdir(), 'versions-muse-'));
  config.travail = root;
  config.lecture = [root];
  const original = join(root, 'duo.mscz'),
    id = randomUUID();
  const b = fs.readFileSync(
    new URL('../examples/simple.mscz', import.meta.url),
  );
  fs.writeFileSync(original, b);
  const s = { id, original, empreinte: hash(b), versions: [], relecture: false };
  commit(s, b, 'Import', 1);
  assert.throws(() => restore(id), /PREMIERE_VERSION/);
  for (const n of [2, 3]) commit(s, edit(b, [{ type: 'titre', valeur: String(n) }]), 'titre', 1);
  assert.equal(restore(id).sha256, s.versions[1].sha256);
  assert.equal(restore(id).sha256, s.versions[0].sha256);
  restore(id, 3);
  commit(state(id), edit(b, [{ type: 'titre', valeur: 'nouveau' }]), 'titre', 1);
  assert.equal(restore(id).sha256, s.versions[2].sha256);
  assert.equal(restore(id).sha256, s.versions[1].sha256);
  fs.renameSync(original, join(root, 'ailleurs.mscz'));
  assert.ok(history(id).conflit);
  assert.equal(history(id).versions.length, 9);
  assert.throws(() => restore(id));
});
