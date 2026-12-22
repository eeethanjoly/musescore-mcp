import test from 'node:test';
import fs from 'node:fs';
import assert from 'node:assert/strict';
import { score, kids, one, val } from '../build/mcp/score.js';
import { edit, add } from '../build/mcp/edit.js';
import { candidate } from '../build/mcp/layout.js';
import { compileEditorialProfile } from '../build/service/editorial-score.js';
import { musicXmlHits, compareHits } from '../build/mcp/music.js';
import { separate } from '../build/mcp/media.js';
const simple = fs.readFileSync(
  new URL('../examples/simple.mscz', import.meta.url),
);
test('FIAB-1 : le cadre intermédiaire reste en place', () => {
  const s = score(simple),
    profil = compileEditorialProfile(s.entries.get('score_style.mss'), simple, { name: 'Test' });
  profil.headerFramesXml.push('<VBox><Text><style>subtitle</style><text>__________</text></Text></VBox>');
  for (const e of kids(s.staves[0], 'VBox')) e.parentNode.removeChild(e);
  for (const [bar, role, label] of [
    [0, 'title', 'Essai'],
    [0, 'composer', 'Auteur'],
    [2, 'title', 'INTERMEDE'],
  ]) {
    const frame = add(s.staves[0], 'VBox', undefined, s.measures[0][bar]);
    const text = add(frame, 'Text');
    add(text, 'style', role);
    add(text, 'text', label);
  }
  const { data } = candidate(s.pack(), { bandeau: 'colonnes' }, { profil, preferences: {} });
  const st = kids(score(data).staves[0]);
  assert.equal(
    st
      .slice(
        0,
        st.findIndex((e) => e.textContent.includes('INTERMEDE')),
      )
      .filter((e) => e.tagName === 'Measure').length,
    2,
  );
});
test('FIAB-2 : deux indications distinctes dans la partie', () => {
  const s = score(edit(simple, [{ type: 'ajouter_instrument', valeur: 'flute' }]));
  const v = one(s.measures[0][0], 'voice');
  for (const t of ['B', 'A']) add(add(v, 'SystemText', undefined, v.firstChild), 'text', t);
  assert.deepEqual(
    Array.from(score(separate(s.pack(), 1)).body.getElementsByTagName('SystemText'), (x) =>
      val(x, 'text'),
    ).slice(0, 2),
    ['A', 'B'],
  );
});
test('FIAB-3 : permutation de deux parties', () => {
  const xml = (notes) =>
    musicXmlHits(
      Buffer.from(
        '<score-partwise>' +
          notes
            .map(
              (n) =>
                '<part><measure><note><pitch><step>' +
                n +
                '</step><octave>4</octave></pitch><duration>4</duration></note></measure></part>',
            )
            .join('') +
          '</score-partwise>',
      ),
    );
  assert.ok(compareHits(xml(['C', 'E']), xml(['E', 'C']), false).ecarts > 0);
});
