import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { z } from 'zod';
import { clientError, feedback, progress } from './guard.js';
import { preview, branchRequest, branch, recent, backup, recoverCopy, compact } from './atelier.js';
import { capabilities, listeningSheet } from './receipts.js';
import { check } from './score.js';
import {
  history,
  restore,
  locked,
  expected,
  importer,
  version,
  state,
  verify,
  revision,
  journal,
} from './workspace.js';
import { summary, score } from './score.js';
const server = new McpServer({ name: 'musescore-local', version: revision });
const n = z.number().int().positive(),
  id = z.string().uuid();
function tool<T extends z.ZodRawShape>(
  name: string,
  description: string,
  schema: T,
  action: (a: z.infer<z.ZodObject<T>>, signal: AbortSignal) => unknown,
) {
  server.registerTool<z.ZodRawShape, z.ZodObject>(
    name,
    {
      description,
      inputSchema: z.strictObject(schema),
      annotations: {
        readOnlyHint: ['lire', 'comparer', 'voir', 'copies'].includes(name),
        destructiveHint: ['historique', 'modifier', 'styles', 'appliquer_style', 'mise_en_page'].includes(
          name,
        ),
        openWorldHint: false,
      },
    },
    async (args, extra) => {
      try {
        const token = extra._meta?.progressToken;
        let tick = 0;
        const send = (message: string) => {
          if (token !== undefined)
            void extra
              .sendNotification({
                method: 'notifications/progress',
                params: { progressToken: token, progress: ++tick, message },
              })
              .catch(() => {});
        };
        const result: any = await feedback.run(send, () =>
          locked(extra.signal, async () => {
            progress('En cours · ' + name);
            return action(z.strictObject(schema).parse(args) as z.infer<z.ZodObject<T>>, extra.signal);
          }),
        );
        const { images = [], ...data } = result;
        return {
          content: [
            { type: 'text' as const, text: JSON.stringify(data) },
            ...images.map((b: Buffer) => ({
              type: 'image' as const,
              mimeType: 'image/png',
              data: b.toString('base64'),
            })),
          ],
        };
      } catch (e) {
        return {
          isError: true,
          content: [{ type: 'text' as const, text: clientError(e) }],
        };
      }
    },
  );
}
tool(
  'diagnostic',
  'Vérifie MuseScore et les chemins. tester=true écrit le dernier essai audio et PDF local.',
  { tester: z.boolean().optional(), modele: z.string().optional() },
  (a, sig) => capabilities(sig, a.tester, a.modele),
);
tool(
  'importer',
  'Crée une copie versionnée depuis un chemin absolu autorisé.',
  { fichier: z.string().max(800) },
  (a, sig) => importer(a.fichier, sig),
);
tool(
  'lire',
  'Résumé ou 1 à 16 mesures. Vue compacte paginée par défaut, xml=true pour la source.',
  {
    id,
    debut: n.optional(),
    fin: n.optional(),
    version: n.optional(),
    xml: z.boolean().optional(),
    offset: z.number().int().nonnegative().optional(),
  },
  (a) => {
    const s = state(a.id),
      v = a.version ?? s.versions.length;
    check(!a.fin || a.debut, 'Préciser la mesure de début avec la fin.');
    const b = version(s, v),
      info = summary(score(b), a.debut, a.fin);
    if (!a.xml) delete info.detail;
    return {
      version: v,
      ...info,
      debut: a.debut,
      fin: a.fin ?? a.debut,
      ...(a.debut && !a.xml ? compact(b, a.debut, a.fin ?? a.debut, a.offset ?? 0) : {}),
      pages: s.versions[v - 1].pages,
      statut: s.relecture ? 'à relire' : undefined,
    };
  },
);
tool(
  'historique',
  'Liste les versions. revenir crée une copie du numéro indiqué, annuler revient à la précédente.',
  { id, revenir: n.optional(), annuler: z.boolean().optional(), versionAttendue: n.optional() },
  (a) => {
    if (a.revenir && a.annuler) throw Error('Choisir une seule action');
    if (a.revenir || a.annuler) expected(journal(a.id), a.versionAttendue);
    return a.revenir || a.annuler ? restore(a.id, a.revenir) : history(a.id);
  },
);
import { exportFiles, view } from './media.js';
const formats = z
  .array(z.enum(['pdf', 'mp3', 'wav', 'mid', 'musicxml', 'mscz', 'png']))
  .min(1)
  .max(7);
tool(
  'exporter',
  'Livre chaque format contrôlé dans un dossier unique.',
  { id, formats, parties: z.array(n).min(1).max(32).optional(), museSounds: z.boolean().optional() },
  (a, sig) => exportFiles(a.id, a.formats, sig, a.parties, a.museSounds),
);
tool(
  'voir',
  'Page à 90 ppp ou zone en pixels depuis le coin supérieur gauche.',
  {
    id,
    page: n,
    zone: z
      .strictObject({
        x: z.number().int().nonnegative(),
        y: z.number().int().nonnegative(),
        largeur: n,
        hauteur: n,
      })
      .optional(),
  },
  (a, sig) => view(a.id, a.page, sig, a.zone),
);
import { operation, modify } from './edit.js';
import { compare, inspect, savePreviews } from './inspect.js';
tool(
  'modifier',
  'Enregistre une version par liste atomique, sauf simulation. Temps en noires, départ 1. Préciser mesure, portée, voix et temps ou eid. Hauteur MIDI, valeur selon opération. Pour une action globale ou destructive, simuler puis demander accord et renvoyer validation avec la même version.',
  {
    id,
    operations: z.array(operation).min(1).max(128),
    versionAttendue: n,
    simuler: z.boolean().optional(),
    validation: z.string().optional(),
  },
  (a, sig) => {
    const p = preview(a.id, a.operations, a.versionAttendue);
    if (a.simuler || (!a.validation && p.confirmationRequise)) return p;
    check(!a.validation || p.validation === a.validation, 'Aperçu dépassé. Refaire la simulation.');
    return modify(a.id, a.operations, sig, a.versionAttendue);
  },
);
tool(
  'comparer',
  'Différences de contenu et de présentation entre versions.',
  {
    id,
    avant: n,
    apres: n.optional(),
    debut: n.optional(),
    offset: z.number().int().nonnegative().optional(),
  },
  (a) => {
    const s = state(a.id);
    return compare(version(s, a.avant), version(s, a.apres), a.debut, a.offset);
  },
);
tool(
  'verifier',
  'Contrôle musical et géométrie, enregistre les aperçus sur disque.',
  { id },
  async (a, sig) => {
    const s = state(a.id),
      result = await inspect(version(s), sig);
    verify(s);
    return {
      ...result,
      apercus: savePreviews(a.id, result.apercus),
      relecture: s.relecture ? 'à relire' : undefined,
    };
  },
);
import { styleName, layout, arrange, styles } from './layout.js';
tool(
  'styles',
  'Lister ou enregistrer un profil local persistant par extraction, création ou modification.',
  {
    action: z.enum(['liste', 'extraire', 'creer', 'modifier']),
    id: id.optional(),
    version: n.optional(),
    nom: styleName.optional(),
    base: styleName.optional(),
    preferences: layout.optional(),
  },
  (a) => styles(a.action, a.nom, a.id, a.base, a.preferences, a.version),
);
tool(
  'appliquer_style',
  'Enregistre une nouvelle version après application du profil et contrôles sur images.',
  { id, nom: styleName, options: layout.optional(), versionAttendue: n },
  (a, sig) => {
    expected(journal(a.id), a.versionAttendue);
    return arrange(a.id, a.options ?? {}, sig, a.nom);
  },
);
tool(
  'mise_en_page',
  'Règle sauts, mesures par ligne, pages et géométrie MSS. Enregistre une nouvelle version avec la meilleure tentative.',
  { id, options: layout, versionAttendue: n },
  (a, sig) => {
    expected(journal(a.id), a.versionAttendue);
    return arrange(a.id, a.options, sig);
  },
);
import { openCopy } from './workspace.js';
tool(
  'ouvrir',
  'Ouvre une nouvelle copie de relecture dans MuseScore. preparerSeulement évite d’ouvrir une fenêtre.',
  { id, preparerSeulement: z.boolean().optional() },
  (a) => openCopy(a.id, a.preparerSeulement),
);
tool(
  'copies',
  'Liste locale, 20 copies par page. Choisir un identifiant explicitement.',
  {
    titre: z.string().max(120).optional(),
    depuis: z.string().date().optional(),
    offset: z.number().int().nonnegative().optional(),
  },
  (a) => recent(a.titre, a.depuis, a.offset),
);
tool(
  'sauvegarde',
  'Sauvegarder le suivi local et les styles ou restaurer dans un nouveau dossier.',
  {
    action: z.enum(['creer', 'restaurer']),
    id: id.optional(),
    sauvegarde: id.optional(),
    source: z.string().optional(),
  },
  (a) => {
    if (a.action === 'creer') {
      check(a.id, 'Choisir la copie à sauvegarder');
      return backup(a.id);
    }
    check(a.sauvegarde, 'Indiquer le numéro de sauvegarde');
    return recoverCopy(a.sauvegarde, a.source);
  },
);
tool(
  'branche',
  'Comparer une relecture ou une copie autorisée à son parent. Choisir les mesures ou la totalité. Après accord, renvoyer validation pour créer une branche.',
  { id, ...branchRequest.shape },
  (a, sig) => branch(a.id, a, sig),
);
tool(
  'fiche',
  'Préparer un dossier hors ligne avant et après, avec son facultatif.',
  { id, avant: n, audio: z.boolean().optional() },
  (a, sig) => listeningSheet(a.id, a.avant, sig, a.audio),
);
await server.connect(new StdioServerTransport());
