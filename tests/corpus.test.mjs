import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { score } from '../build/mcp/score.js';
import { timeline } from '../build/mcp/music.js';
for (const [name, tag] of [
  ['simple', 'Note'],
  ['dense', 'Chord'],
  ['polyphonie-tuplets', 'Tuplet'],
  ['reprises-fins', 'Volta'],
  ['liaisons-pedale', 'Pedal'],
]) {
  test('Exercice, ' + name, (ctx) => {
    const file = new URL('../examples/' + name + '.mscz', import.meta.url);
    assert.ok(fs.existsSync(file));
    const s = score(fs.readFileSync(file));
    assert.ok(s.body.getElementsByTagName(tag).length);
    const result = timeline(s);
    assert.deepEqual(result.issues, []);
    assert.ok(result.hits.length);
    if (tag === 'Tuplet') assert.ok(result.events.some((e) => e.voice > 1));
    if (tag === 'Volta') assert.ok(s.body.getElementsByTagName('endRepeat').length);
  });
}
