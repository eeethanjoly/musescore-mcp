import { progress } from './guard.js';
import fs from 'node:fs';
import { AsyncLocalStorage } from 'node:async_hooks';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { setTimeout as delay } from 'node:timers/promises';
import { ecrireJson } from './files.js';
import { check } from './score.js';

type Local = (...parts: string[]) => string;
type Owner = { protocol: 'mcp-score-1'; pid: number; token: string };
const active = new AsyncLocalStorage<string>();
// Garder la transaction vivante même quand le travail attend une promesse sans autre référence.
const transactions = new Set<DatabaseSync>();
const marker = 'proprietaire.json';

export function temp() {
  const root = active.getStore();
  check(root, 'Conversion hors opération protégée');
  return fs.mkdtempSync(join(root, 'essai-'));
}

function identity(path: string) {
  const st = fs.lstatSync(path, { bigint: true });
  check(st.isFile() && st.ino !== 0n, 'Verrou non identifiable');
  return [st.dev, st.ino].join('/');
}
function folder(local: Local, owner: Owner) {
  check(
    owner?.protocol === 'mcp-score-1' &&
      Number.isSafeInteger(owner.pid) &&
      owner.pid > 0 &&
      typeof owner.token === 'string' &&
      /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(owner.token),
    'Verrou inconnu, reprise refusée',
  );
  return local('.mcp-travail-' + owner.token);
}

// Le dossier est identifié par le même fichier NTFS que le verrou publié.
// Aucun balayage des anciens dossiers ni suppression à partir d'un chemin lu dans un fichier.
function release(local: Local, owner: Owner, key: string) {
  const root = folder(local, owner),
    lock = local('.occupe');
  check(identity(lock) === key, 'Le propriétaire du verrou a changé');
  // Si l'arrêt survient entre unlink et rmdir, ne pas toucher au répertoire vide non identifiable.
  const entries = fs.existsSync(root) ? fs.readdirSync(root) : [];
  if (entries.length) {
    check(identity(local(root, marker)) === key, 'Dossier temporaire remplacé, nettoyage refusé');
    for (const entry of entries) {
      if (entry === marker) continue;
      check(/^essai-[A-Za-z0-9]{6}$/.test(entry), 'Contenu temporaire inconnu, nettoyage refusé');
      const dir = local(root, entry);
      check(fs.lstatSync(dir).isDirectory(), 'Répertoire temporaire incorrect');
      fs.rmSync(dir, { recursive: true, maxRetries: 3, retryDelay: 100 });
    }
    fs.unlinkSync(local(root, marker));
    fs.rmdirSync(root);
  }
  check(identity(lock) === key, 'Verrou remplacé');
  fs.unlinkSync(lock);
}

function recover(local: Local) {
  const lock = local('.occupe');
  const stat = fs.lstatSync(lock, { throwIfNoEntry: false });
  if (!stat) return true;
  check(stat.isFile() && stat.size <= 1024, 'Verrou illisible');
  const key = identity(lock),
    text = fs.readFileSync(lock, 'utf8').trim();
  // Ancien client : il peut être en train de publier son PID.
  if (!text) {
    check(Date.now() - stat.mtimeMs < 1500, 'Verrou vide, vérifier le propriétaire');
    return false;
  }
  let record;
  try {
    record = JSON.parse(text);
  } catch {
    throw Error('Verrou illisible, reprise refusée');
  }
  if (typeof record === 'number') {
    check(Number.isSafeInteger(record) && record > 0 && record <= 2147483647, 'PID de verrou invalide');
    try {
      process.kill(record, 0);
      return false;
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code !== 'ESRCH') return false;
    }
    check(identity(lock) === key, 'Verrou remplacé');
    fs.unlinkSync(lock);
  } else {
    // Un marqueur publié par un autre processus vivant reste protégé même
    // si le volume n'assure pas l'exclusion attendue.
    const root = folder(local, record);
    if (record.pid !== process.pid && fs.existsSync(local(root, marker))) {
      try {
        process.kill(record.pid, 0);
        return false;
      } catch (e) {
        if ((e as NodeJS.ErrnoException).code !== 'ESRCH') return false;
      }
    }
    release(local, record, key);
  }
  return true;
}

export async function withOperation<T>(local: Local, signal: AbortSignal, fn: () => Promise<T>) {
  signal.throwIfAborted();
  fs.mkdirSync(local(), { recursive: true });
  // Le noyau libère le verrou de fichier même si le serveur est arrêté de force.
  // Ce fichier est exclusivement dédié à l'exclusion, sans accès à la bibliothèque.
  const db = new DatabaseSync(local('.mcp-exclusion.sqlite'), { timeout: 0 });
  transactions.add(db);
  try {
    for (let i = 0; ; i++) {
      signal.throwIfAborted();
      try {
        db.exec('BEGIN IMMEDIATE');
        break;
      } catch (e) {
        if (i % 30 === 0)
          progress('En attente d’une autre conversion. Position exacte entre clients inconnue.');
        if ((e as { errcode?: number }).errcode !== 5) throw e;
        check(i < 3600, 'Une autre opération est en cours');
        await delay(150, undefined, { signal });
      }
    }
    const owner: Owner = { protocol: 'mcp-score-1', pid: process.pid, token: randomUUID() };
    const root = folder(local, owner),
      lock = local('.occupe'),
      stamp = join(root, marker);
    fs.mkdirSync(root);
    let published = false;
    try {
      ecrireJson(stamp, owner);
      const key = identity(stamp);
      for (let i = 0; ; i++) {
        signal.throwIfAborted();
        try {
          if (recover(local)) {
            fs.linkSync(stamp, lock);
            published = true;
            break;
          }
        } catch (e) {
          if (i > 10 || !['EEXIST', 'ENOENT'].includes((e as NodeJS.ErrnoException).code ?? '')) throw e;
        }
        check(i < 3600, 'Ancien client occupé, vérifier le verrou');
        await delay(150, undefined, { signal });
      }
      let result: T;
      try {
        result = await active.run(root, fn);
      } catch (error) {
        try {
          release(local, owner, key);
        } catch {
          progress('Nettoyage à reprendre');
        }
        throw error;
      }
      try {
        release(local, owner, key);
      } catch {
        const message = 'Résultat conservé. Nettoyage à reprendre, ne pas répéter l’écriture.';
        if (result && typeof result === 'object' && Object.isExtensible(result))
          Object.assign(result, { avertissementNettoyage: message });
        progress(message);
      }
      return result;
    } finally {
      if (!published) {
        if (fs.existsSync(stamp)) fs.unlinkSync(local(root, marker));
        fs.rmdirSync(local(root));
      }
    }
  } finally {
    transactions.delete(db);
    db.close();
  }
}
