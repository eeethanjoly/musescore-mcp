import fs from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { ecrireJson, ecrireTexte, lireJson } from './files.js';
import {
  local,
  hash,
  read,
  original,
  version,
  state,
  verify,
  temp,
  pages,
  convert,
  diagnostic,
  recognize,
} from './workspace.js';
import { check, score } from './score.js';
import { compare } from './inspect.js';
import { timeline, compareHits } from './music.js';
import { audioFile, positions } from './media.js';
import { clientError, progress } from './guard.js';

export async function capabilities(signal: AbortSignal, test = false, model?: string) {
  const d = await diagnostic(signal),
    result = local('capacites.json');
  const stamp = hash(Buffer.from(JSON.stringify([d.version, d.revision, d.basic, d.pdf, d.banques])));
  const prior = lireJson(result);
  if (!test)
    return {
      ...d,
      options: {
        pdf: d.pdf ? 'détecté' : 'absent',
        son: d.basic ? 'détecté' : 'absent',
        museSounds: d.banques.length ? 'détecté' : 'absent',
      },
      dernierEssai: prior?.stamp === stamp ? prior.bilan : undefined,
    };
  const sample = read(
    fileURLToPath(new URL('../../examples/simple.mscz', import.meta.url)),
  );
  const bilan: Record<string, unknown> = {
    date: new Date().toISOString(),
    pdf: d.pdf ? 'détecté' : 'absent',
    son: d.basic ? 'détecté' : 'absent',
    museSounds: d.banques.length ? 'détecté' : 'absent',
  };
  if (d.pdf)
    try {
      progress('Essai de reconnaissance sur exercice');
      const pdf = read((await convert(sample, 'pdf', signal)).out);
      const recognized = await recognize(pdf, signal);
      const converted = read((await convert(recognized.data, 'mscz', signal, recognized.format)).out);
      const diff = compareHits(timeline(score(sample)).hits, timeline(score(converted)).hits, false);
      bilan.pdf = diff.ecarts ? 'écarts à relire' : 'validé sur exercice';
    } catch (e) {
      signal.throwIfAborted();
      bilan.pdf = clientError(e);
    }
  try {
    progress('Essai du piano');
    const data = model ? original(model) : sample;
    const notes = timeline(score(data)).hits.length;
    check(notes > 0 && notes <= 128, 'Choisir un modèle court de 1 à 128 notes.');
    const base = await audioFile(data, 'mp3', signal);
    bilan.son = base.tracks.some(
      (t: any) => t.type === 'fluid_soundfont' && (t.name === 'MS Basic' || t.category === 'MS Basic'),
    )
      ? 'MS Basic validé'
      : 'moteur non confirmé';
    if (model || d.banques.length) {
      const trial = await audioFile(data, 'mp3', signal, 'MuseSounds');
      const tracks = trial.tracks.filter((t: any) => t.instrumentId !== 'metronome');
      bilan.museSounds =
        tracks.length &&
        tracks.every((t: any) => ['musesampler', 'muse_sampler'].includes(t.type)) &&
        hash(base.data) !== hash(trial.data)
          ? 'validé'
          : 'non confirmé';
    }
  } catch (e) {
    signal.throwIfAborted();
    bilan.erreurSon = clientError(e);
  }
  ecrireJson(result, { stamp, bilan });
  return { ...d, dernierEssai: bilan };
}
export async function listeningSheet(id: string, from: number, signal: AbortSignal, audio = true) {
  const s = state(id),
    before = version(s, from),
    after = version(s);
  const diff = compare(before, after);
  const root = temp();
  const zones = diff.musique.map((x) => 'Portée ' + x.portee + ' · mesure ' + x.mesure);
  const blocks: string[] = [];
  const safe = (s: string) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  for (const [index, data] of [before, after].entries()) {
    progress(index ? 'Fiche après modification' : 'Fiche avant modification');
    const files = await pages(data, signal);
    let sound = '<p>Écoute non demandée.</p>';
    if (audio)
      try {
        const track = await audioFile(data, 'mp3', signal);
        const name = 'lecture-' + index + '.mp3';
        const basic = track.tracks.some(
          (t: any) => t.type === 'fluid_soundfont' && (t.name === 'MS Basic' || t.category === 'MS Basic'),
        );
        const times = await positions(data, signal);
        const secs = track.stats.durationSeconds;
        const uncertain =
          times.duree === null || Math.abs(secs - times.duree) > Math.max(4, times.duree * 0.06);
        ecrireTexte(join(root, name), track.data);
        sound =
          '<p>' +
          (basic ? 'MS Basic' : 'Moteur non confirmé') +
          ' · ' +
          secs.toFixed(1) +
          ' s · ' +
          (uncertain ? 'durée à vérifier' : 'durée cohérente') +
          '</p><audio controls preload="none" src="' +
          name +
          '"></audio>';
      } catch (e) {
        signal.throwIfAborted();
        sound = '<p>Son à vérifier. ' + safe(clientError(e)) + '</p>';
      }
    const images = files.map((f, i) => {
      const name = 'partition-' + index + '-' + (i + 1) + '.png';
      ecrireTexte(join(root, name), read(f));
      return (
        '<a href="' +
        name +
        '"><img loading="lazy" alt="Partition, page ' +
        (i + 1) +
        '" src="' +
        name +
        '"></a>'
      );
    });
    blocks.push(
      '<section><h2>' +
        (index ? 'Après · v' + s.versions.length : 'Avant · v' + from) +
        '</h2>' +
        sound +
        images.join('') +
        '</section>',
    );
  }
  const html =
    '<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src \'self\' file:; media-src \'self\' file:; style-src \'unsafe-inline\'"><title>Relecture musicale</title><style>body{margin:4%;font:17px/1.5 Segoe UI,sans-serif;background:#f6f3eb;color:#172e29}h1,h2{font-family:Georgia,serif}main{display:grid;grid-template-columns:1fr 1fr;gap:3%}section{min-width:0}img,audio{width:100%}img{margin:1rem 0}@media(max-width:720px){main{display:block}}</style><h1>Relecture musicale</h1><p>' +
    safe(zones.join(' · ') || 'Aucune mesure modifiée') +
    '</p><p>' +
    diff.total +
    ' positions différentes. Vérifier les annotations, les titres et les sauts de page à la lecture. ' +
    (s.relecture ? 'Source PDF à relire.' : '') +
    '</p><main>' +
    blocks.join('') +
    '</main></html>';
  ecrireTexte(join(root, 'index.html'), html);
  signal.throwIfAborted();
  verify(s);
  version(s);
  const out = local(id, 'Exports', 'Relecture-' + randomUUID());
  fs.mkdirSync(local(id, 'Exports'), { recursive: true });
  fs.renameSync(root, out);
  return {
    fiche: join(out, 'index.html'),
    version: s.versions.length,
    conseil: 'Pour partager, copier le dossier complet après vérification des crédits et du contenu.',
  };
}
