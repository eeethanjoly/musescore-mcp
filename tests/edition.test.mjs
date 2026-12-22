import test from 'node:test';
import assert from 'node:assert/strict';
import { writeScoreArchive } from '../build/service/editorial-score.js';
import { score, summary } from '../build/mcp/score.js';
import { edit } from '../build/mcp/edit.js';
import { timeline } from '../build/mcp/music.js';
import { compare } from '../build/mcp/inspect.js';
const chord =
  '<Chord><durationType>quarter</durationType><Note><pitch>60</pitch><tpc>14</tpc></Note></Chord>';
const measure = '<Measure><voice>' + chord.repeat(4) + '</voice></Measure>';
const b = writeScoreArchive(
  new Map([
    [
      'score.mscx',
      Buffer.from(
        '<museScore version="4.70"><Score><Part id="1"><Staff id="1"/><trackName>Piano</trackName></Part><Staff id="1">' +
          measure.repeat(4) +
          '</Staff></Score></museScore>',
      ),
    ],
  ]),
);
const target = { mesure: 1, portee: 1, voix: 1, temps: 1 };
test('Lot invalide ou incomplet, source conservée', () => {
  const copy = Buffer.from(b);
  assert.throws(
    () =>
      edit(b, [
        { ...target, type: 'hauteur', hauteur: 61 },
        { ...target, type: 'duree', valeur: 'half' },
      ]),
    /Durée/,
  );
  assert.deepEqual(b, copy);
  assert.throws(() => edit(b, [{ type: 'hauteur', mesure: 1, hauteur: 60 }]));
  assert.throws(() => edit(b, [{ ...target, type: 'hauteur', hauteur: 60, tpc: 15 }]));
});
test('accord ambigu, transformation et silence', () => {
  const a = edit(b, [{ ...target, type: 'note', hauteur: 64 }]);
  assert.throws(() => edit(a, [{ ...target, type: 'hauteur', hauteur: 67 }]), /ambigu/);
  assert.equal(summary(score(edit(a, [{ ...target, type: 'supprimer_note', note: 2 }]))).notes, 16);
  assert.equal(summary(score(edit(a, [{ ...target, type: 'silence' }]))).notes, 15);
});
test('Modification ciblée, ajouts, suppression et instruments', () => {
  const c = edit(b, [
    { ...target, type: 'hauteur', hauteur: 62 },
    { ...target, type: 'nuance', valeur: 'p' },
    { type: 'ajouter_mesures', nombre: 2 },
    { type: 'retirer_fin_vide' },
  ]);
  assert.deepEqual(compare(b, c).musique, [{ portee: 1, mesure: 1 }]);
  const duo = edit(c, [{ type: 'ajouter_instrument', valeur: 'flute' }]);
  assert.equal(score(duo).staves.length, 2);
  assert.equal(score(edit(duo, [{ type: 'supprimer_instrument', valeur: 2 }])).staves.length, 1);
});
test('Voix nouvelle et remplacement de silence', () => {
  const moved = edit(b, [{ ...target, type: 'deplacer', versVoix: 2 }]);
  const events = timeline(score(moved)).events;
  assert.equal(events.find((x) => x.voice === 2).e.tagName, 'Chord');
  const restored = edit(moved, [{ ...target, type: 'supprimer_silence', hauteur: 62 }]);
  assert.equal(timeline(score(restored)).hits.length, 17);
});
test('Voix, doigtés, texte, symboles et liaisons', () => {
  const c = edit(b, [
    { type: 'titre', valeur: 'Essai' },
    ...[
      ['paroles', 'La'],
      ['doigte', '2'],
      ['tenue', null],
      ['articulation', 'articStaccatoAbove'],
      ['ornement', 'ornamentTrill'],
      ['soufflet', 'crescendo'],
      ['pedale', null],
      ['fin_alternative', 1],
    ].map(([type, valeur]) => ({
      ...target,
      type,
      valeur,
      fin: type === 'tenue' ? 1 : 2,
      tempsFin: type === 'tenue' ? 2 : 1,
    })),
  ]);
  assert.deepEqual(timeline(score(c)).issues, []);
  assert.equal(summary(score(c)).title, 'Essai');
});

test('BACK-1 et BACK-9 : refuser une cible ignorée', () => {
  assert.throws(() => edit(b, [{ ...target, type: 'transposer', valeur: 2 }]), /globale/);
  const a = edit(b, [{ ...target, type: 'note', hauteur: 64 }]);
  assert.throws(() => edit(a, [{ ...target, type: 'silence', note: 2 }]), /supprimer_note/);
});
test('BACK-2 : une octave conserve le ré bémol', () => {
  const flat = edit(b, [{ ...target, type: 'hauteur', hauteur: 61, tpc: 9 }]);
  for (const valeur of [0, 12, -12]) {
    const s = score(edit(flat, [{ type: 'transposer', valeur }]));
    assert.equal(s.body.getElementsByTagName('tpc')[0].textContent, '9');
    assert.equal(Number(s.body.getElementsByTagName('pitch')[0].textContent), 61 + valeur);
  }
});
test('BACK-3 : préserver les pistes restantes, refuser une correspondance incertaine', () => {
  const s = score(b);
  const mix = { master: { volumeDb: 4 }, tracks: [{ partId: 1, volumeDb: 5 }] };
  s.entries.set('audiosettings.json', Buffer.from(JSON.stringify(mix)));
  const duo = score(edit(s.pack(), [{ type: 'ajouter_instrument', valeur: 'flute' }]));
  assert.deepEqual(JSON.parse(duo.entries.get('audiosettings.json')), mix);
  duo.entries.set(
    'audiosettings.json',
    Buffer.from(JSON.stringify({ ...mix, tracks: [...mix.tracks, { partId: 2 }] })),
  );
  const solo = score(edit(duo.pack(), [{ type: 'supprimer_instrument', valeur: 2 }]));
  assert.deepEqual(JSON.parse(solo.entries.get('audiosettings.json')), mix);
  s.entries.set('audiosettings.json', Buffer.from('{"tracks":[{}]}'));
  assert.throws(() => edit(s.pack(), [{ type: 'ajouter_instrument', valeur: 'flute' }]), /Mixage/);
});
