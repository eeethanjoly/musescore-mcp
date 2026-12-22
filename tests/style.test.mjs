import test from 'node:test';
import fs from 'node:fs';
import assert from 'node:assert/strict';
import { candidate, styleName } from '../build/mcp/layout.js';
import { score, kids, one, val } from '../build/mcp/score.js';
import { compare } from '../build/mcp/inspect.js';
import { compileEditorialProfile } from '../build/service/editorial-score.js';
test('Style, limites et identité musicale', (ctx) => {
  const path = new URL('../examples/simple.mscz', import.meta.url);
  if (!fs.existsSync(path)) return ctx.skip('Corpus local absent');
  const b = fs.readFileSync(path);
  const profil = compileEditorialProfile(score(b).entries.get('score_style.mss'), b, { name: 'Exercice' });
  assert.ok(!JSON.stringify(profil.headerFramesXml).includes('parcours simple'));
  const { data } = candidate(
    b,
    { parLigne: 4, reglages: { spatium: 1.55 }, sauts: [{ mesure: 8, type: 'page' }] },
    { profil, preferences: {} },
  );
  const ms = score(data).measures[0];
  assert.deepEqual(
    ms.slice(0, 4).map((m) => val(one(m, 'LayoutBreak'), 'subtype')),
    ['nobreak', 'nobreak', 'nobreak', 'line'],
  );
  assert.equal(val(one(ms[7], 'LayoutBreak'), 'subtype'), 'page');
  assert.ok(compare(b, data).identique);
  assert.throws(() => candidate(b, { sauts: [{ mesure: 999, type: 'line' }] }));
  assert.throws(() => candidate(b, { reglages: { spatium: 10 } }));
  assert.throws(() => candidate(b, { reglages: { swingRatio: 20 } }));
  assert.throws(() => styleName.parse('../toto'));
});
