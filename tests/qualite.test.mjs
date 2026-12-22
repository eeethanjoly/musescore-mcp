import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { score, one, kids, summary, parse } from '../build/mcp/score.js';
import { edit, add, verifyAnnotations } from '../build/mcp/edit.js';
import { compare } from '../build/mcp/inspect.js';
import { timeline, compareHits } from '../build/mcp/music.js';
import { playback, eventTimes } from '../build/mcp/playback.js';
import { couverture } from '../build/mcp/media.js';
const read = (n) =>
  fs.readFileSync(new URL('../examples/' + n + '.mscz', import.meta.url));
const b = read('simple'),
  target = { portee: 1, mesure: 1, voix: 1, temps: 1 };
test('Écarts par position, voix et partie', () => {
  const hits = [1, 2, 3, 4, 5].map((start) => ({ part: 1, staff: 1, voice: 1, start, length: 1, pitch: 60 }));
  assert.equal(compareHits(hits, hits.slice(1), false).ecarts, 1);
  assert.equal(
    compareHits(
      hits,
      hits.map((h) => ({ ...h, voice: 2 })),
      false,
      true,
    ).ecarts,
    5,
  );
  assert.equal(
    compareHits(
      hits,
      hits.map((h) => ({ ...h, length: 2 })),
      true,
    ).dureesModifiees,
    5,
  );
});
test('Deux fins alternatives et chronologie bornée', () => {
  const p = playback(score(read('reprises-fins')));
  assert.deepEqual(
    p.ordre.map((i) => i + 1),
    [1, 2, 3, 4, 5, 6, 7, 8, 1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14, 15, 16],
  );
  assert.ok(p.secondes > 0);
  for (const x of ['', '-1', 'a', '0'])
    assert.throws(() =>
      eventTimes(kids(parse('<events><event position="1"/><event position="' + x + '"/></events>'))),
    );
  assert.equal(couverture(['couverture des polices incomplète.']), false);
});
test('Parties, changements ajoutés et supprimés, orthographe', () => {
  const c = edit(b, [{ type: 'ajouter_instrument', valeur: 'flute' }]);
  const comp = compare(b, c);
  assert.equal(comp.instruments[0].action, 'ajout');
  assert.ok(comp.musique.every((x) => x.portee > 0));
  assert.ok(comp.changements.some((x) => x.action === 'ajout'));
  assert.ok(compare(c, b).changements.some((x) => x.action === 'suppression'));
  const no = score(b);
  no.entries.delete('score_style.mss');
  no.entries.delete('META-INF/container.xml');
  assert.equal(compare(no.pack(), no.pack()).apparence.style, false);
});
test('Voix principale vide, seconde voix vide et groupe irrégulier local', () => {
  const s = score(b);
  add(s.measures[0][0], 'voice');
  assert.deepEqual(timeline(s).issues, []);
  const voice = one(s.measures[0][0], 'voice');
  while (voice.firstChild) voice.removeChild(voice.firstChild);
  assert.ok(timeline(s).issues.some((x) => x.includes('vide')));
  const events = timeline(score(read('polyphonie-tuplets'))).events;
  assert.ok(events.some((e) => e.tuplet) && events.some((e) => !e.tuplet));
});
test('Armure au début de la plage et annotations conservées', () => {
  const s = score(b);
  const m = one(s.measures[0][1], 'voice');
  add(add(m, 'KeySig', undefined, m.firstChild), 'concertKey', -3);
  assert.equal(summary(s, 2, 2).armure, -3);
  const marked = score(edit(b, [{ ...target, type: 'nuance', valeur: 'p' }]));
  assert.throws(() => verifyAnnotations(marked, score(b), ['nuance']));
  assert.deepEqual(verifyAnnotations(marked, marked, ['nuance']).controles, ['nuance']);
});
