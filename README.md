<p align="center"><img src="docs/atelier.svg" width="100%" alt="MuseScore MCP pour Codex et Claude Code. La première note de la mesure 2 passe de sol5 à la5." /></p>

# MuseScore MCP

**Modifiez une partition en français avec Codex ou Claude Code.** Le connecteur travaille sur une copie locale, garde les versions et vous laisse vérifier les changements dans MuseScore Studio 4.

[**Télécharger Installer.exe**](https://github.com/eeethanjoly/musescore-mcp/releases/download/v1.2.0/Installer.exe) · [Guide PDF](https://github.com/eeethanjoly/musescore-mcp/releases/download/v1.2.0/Guide-MuseScore-MCP.pdf) · [English](docs/EN.md) · [Tests Windows](https://github.com/eeethanjoly/musescore-mcp/actions/workflows/windows.yml)

Windows x64 · 17 outils MCP · Licence MIT · Projet indépendant, sans affiliation avec MuseScore, OpenAI ou Anthropic.

## Un premier essai en trois demandes

L’installation crée une étude pour piano de 16 mesures et 96 notes. Copiez ces demandes une par une dans la même conversation.

> Avec le connecteur MuseScore, retrouve la copie de l’exercice de 96 notes. Montre la première page et lis la première note de la portée supérieure à la mesure 2.

> Simule le remplacement de ce seul sol5 par un la5. Garde sa durée et attends mon accord.

> Applique la modification sur la copie. Compare les versions, vérifie les 95 autres notes et prépare un PDF.

| Mesure 2, portée supérieure | Temps 1 | Temps 2 | Temps 3 | Temps 4 |
|---|---|---|---|---|
| Avant | **Sol5** | Ré5 | Do5 | Mi5 |
| Après | **La5** | Ré5 | Do5 | Mi5 |

Pour revenir en arrière, demandez « Annule la dernière modification et relis la mesure 2. » La bannière illustre cette mesure en clé de sol. [Ouvrir la partition d’exercice](examples/simple.mscz)

## Installer sur Windows

1. Installez [MuseScore Studio 4](https://musescore.org/fr/download), ouvrez-le une fois, puis fermez-le. Préparez [Codex](https://developers.openai.com/codex/mcp/) ou [Claude Code](https://code.claude.com/docs/en/mcp) en local avec votre compte. Fermez les clients.
2. Téléchargez **Installer.exe** dans [la version 1.2.0](https://github.com/eeethanjoly/musescore-mcp/releases/tag/v1.2.0). Le moteur Node.js est inclus. L’exécutable de cette version est **non signé**. Vérifiez sa provenance et n’abaissez pas les protections Windows.
3. Double-cliquez sur le fichier. Choisissez **1** pour les deux clients, **2** pour Codex ou **3** pour Claude Code. Si nécessaire, sélectionnez le chemin complet de `MuseScore4.exe`. Vérifiez les chemins affichés, puis tapez **O** et Entrée. L’essai réel peut durer plusieurs minutes.
4. Relancez le client choisi. Dans une nouvelle conversation, demandez « Lance le diagnostic du connecteur MuseScore et indique le dossier autorisé. »

**Vous avez déjà la version 1.1.1 ?** Sauvegardez vos copies, fermez les clients et utilisez l’option 5 de l’ancien lanceur avant l’installation. Une autre entrée appelée `musescore` bloque l’ajout pour éviter son écrasement.

## Vos propres partitions

Collez `%USERPROFILE%\MuseScore MCP\Entrees` dans l’Explorateur et placez-y un double de votre partition. Demandez l’import en indiquant son chemin complet. Les travaux, versions et exports se trouvent sous `%USERPROFILE%\MuseScore MCP\Copies`. Terminez une modification avant de passer à l’autre assistant.

| Besoin | Outils disponibles |
|---|---|
| Vérifier le poste et retrouver un travail | `diagnostic`, `copies`, `importer`, `ouvrir` |
| Lire, voir et contrôler | `lire`, `voir`, `verifier`, `comparer` |
| Corriger les notes et la présentation | `modifier`, `styles`, `appliquer_style`, `mise_en_page` |
| Explorer une variante et la conserver | `branche`, `historique`, `sauvegarde` |
| Relire et partager | `fiche`, `exporter` |

- Imports MSCZ, MSCX, MusicXML, XML, MXL et MIDI. Le PDF en entrée nécessite Audiveris, fourni séparément.
- Exports selon les composants disponibles, dont PDF, PNG, MSCZ, MusicXML, MIDI, MP3 et WAV. Vérifiez la banque MS Basic si le son est absent.
- Le serveur fonctionne localement. Les assistants peuvent communiquer au fournisseur du modèle des extraits de partition, du texte, des images et des chemins. [Confidentialité et sécurité](SECURITY.md)

## Aide et retrait

**Connecteur absent** — Relancez le client puis vérifiez les paramètres MCP de Codex ou la commande `/mcp` de Claude Code. L’option **4** de l’installateur teste le serveur et les déclarations locales.

**Désinstallation** — Fermez les clients, relancez `Installer.exe` et choisissez **5**. Les partitions et sauvegardes restent sur le disque. Chaque profil existant modifié a une sauvegarde privée adjacente au fichier d’origine.

[Compiler et tester](docs/BUILD.md) · [Historique](CHANGELOG.md) · [Signaler un problème sans données privées](https://github.com/eeethanjoly/musescore-mcp/issues) · [Licence](LICENSE)

## Code signing policy

[Read the signing and privacy policy](SECURITY.md#code-signing-policy). Version 1.2.0 is unsigned. No certificate or third-party endorsement is claimed.
