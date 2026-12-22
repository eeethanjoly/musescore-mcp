import test from 'node:test';
import assert from 'node:assert/strict';
import { wav } from '../build/mcp/media.js';
import { compareHits, midiHits, musicXmlHits } from '../build/mcp/music.js';
test('WAV flottant, saturation et troncature', () => {
  const b = Buffer.alloc(52);
  b.write('RIFF');
  b.writeUInt32LE(44, 4);
  b.write('WAVEfmt ', 8);
  b.writeUInt32LE(16, 16);
  b.writeUInt16LE(3, 20);
  b.writeUInt16LE(1, 22);
  b.writeUInt32LE(44100, 24);
  b.writeUInt16LE(32, 34);
  b.write('data', 36);
  b.writeUInt32LE(8, 40);
  assert.equal(wav(b).silent, true);
  b.writeFloatLE(1.05, 44);
  assert.equal(wav(b).clippedSamples, 1);
  assert.throws(() => wav(b.subarray(0, 51)));
});
test('MusicXML durée et hauteur vérifiées', () => {
  const hits = musicXmlHits(
    Buffer.from(
      '<score-partwise><part><measure><note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration></note></measure></part></score-partwise>',
    ),
  );
  assert.deepEqual(hits, [{ pitch: 60, start: 0, length: 2 }]);
  for (const change of [{ pitch: 61 }, { length: 1 }, { start: 1 }])
    assert.equal(compareHits(hits, [{ ...hits[0], ...change }], false).ecarts, 1);
  assert.throws(() => midiHits(Buffer.from('invalide')));
});
