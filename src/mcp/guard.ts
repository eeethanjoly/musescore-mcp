import { z } from 'zod';
import { randomUUID } from 'node:crypto';
import { isAbsolute } from 'node:path';
import { AsyncLocalStorage } from 'node:async_hooks';
import { check } from './score.js';
const path = z
  .string()
  .min(1)
  .refine((p) => isAbsolute(p) && !p.includes('\0'));
const optionalPath = z.union([path, z.literal('')]).default('');
const settings = z.object({
  travail: path,
  lecture: z.array(path).nonempty(),
  musescore: path,
  delai: z.number().int().positive().max(7200000),
  audiveris: optionalPath,
  instruments: optionalPath,
});
export function validateConfig(data: unknown) {
  const result = settings.safeParse(data);
  if (!result.success)
    throw Error(
      'REGLAGES — Vérifier ' +
        String(result.error.issues[0]?.path[0] ?? 'reglages.json') +
        '. Chemins absolus et délai positif requis.',
    );
  return result.data;
}
const digest = z.string().regex(/^[a-f0-9]{64}$/),
  n = z.number().int().positive();
export const versionInfo = z.strictObject({
  action: z.string().min(1).max(8192),
  date: z.string().datetime(),
  sha256: digest,
  parent: n.or(z.literal(0)).optional(),
  source: n.optional(),
  pages: n.max(150).optional(),
});
const ledger = z.strictObject({
  schema: z.literal(2).optional(),
  id: z.string().uuid(),
  original: path,
  empreinte: digest,
  relecture: z.boolean(),
  origine: z.strictObject({ id: z.string().uuid(), version: n, nom: z.string().max(100) }).optional(),
  versions: z.array(versionInfo).min(1),
  ouvertures: z
    .array(
      z.strictObject({
        fichier: z.string().regex(/^Relecture-[a-f0-9-]{36}\.mscz$/i),
        sha256: digest,
        version: n.optional(),
      }),
    )
    .optional(),
});
export function validateJournal(value: unknown) {
  const result = ledger.safeParse(value);
  const msg = 'SUIVI — Journal incohérent. Vérifier la sauvegarde en lecture seule.';
  check(result.success, msg);
  const s = result.data;
  for (const [i, v] of s.versions.entries()) {
    check(
      (v.parent ?? 0) <= i && (!v.source || (v.source <= i && v.sha256 === s.versions[v.source - 1].sha256)),
      msg,
    );
  }
  for (const o of s.ouvertures ?? [])
    if (o.version) check(s.versions[o.version - 1]?.sha256 === o.sha256, msg);
  return value as z.infer<typeof ledger>;
}
export function clientError(e: unknown) {
  const ref = randomUUID().slice(0, 8),
    msg = e instanceof Error ? e.message : '';
  const code = (e as NodeJS.ErrnoException)?.code;
  let text = 'TRAITEMENT — Action impossible. Vérifier le fichier et les paramètres.';
  if (code === 'ENOENT')
    text = 'ABSENT — Fichier introuvable. Vérifier son emplacement ou rétablir la source.';
  else if (code === 'ENOSPC') text = 'DISQUE — Libérer de la place dans le dossier de travail.';
  else if (code === 'EPERM' || code === 'EACCES')
    text = 'ACCES — Vérifier les droits sur le dossier de travail.';
  else if (/Délai|timed out/i.test(msg))
    text = 'DELAI — Délai dépassé. Réessayer sur un extrait ou ajuster le délai.';
  else if (/exécuté|exécutable introuvable/.test(msg))
    text = 'LOGICIEL — Vérifier le chemin de MuseScore ou du logiciel de reconnaissance.';
  else if (e instanceof Error && e.name === 'AbortError')
    text = 'ANNULE — Consulter le bilan des formats déjà conservés.';
  else if (
    e instanceof Error &&
    e.constructor === Error &&
    !code &&
    msg.length < 380 &&
    !/[\\/]|[A-Za-z]:|@|[a-zA-Z0-9_-]{40}|(token|secret|password|api.key)/i.test(msg)
  )
    text = (/^[A-Z_]+ — /.test(msg) ? '' : 'CONTROLE — ') + msg;
  if (process.env.MUSESCORE_TRACE === '1')
    console.error(
      JSON.stringify({
        date: new Date().toISOString(),
        ref,
        categorie: text.split(' ')[0],
        code: typeof code === 'string' && /^E[A-Z]{1,14}$/.test(code) ? code : undefined,
        type: e instanceof TypeError ? 'TypeError' : e instanceof RangeError ? 'RangeError' : 'Error',
      }),
    );
  return text + ' [réf. ' + ref + ']';
}
export const feedback = new AsyncLocalStorage<(phase: string) => void>();
export function progress(phase: string) {
  feedback.getStore()?.(phase);
}
