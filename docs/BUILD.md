# Reproduire les essais

Sur Windows x64, utiliser Node.js officiel 24.20.0 x64, npm et Python 3.11 ou plus récent. La fabrication du lanceur utilise le compilateur C# du .NET Framework 4 de Windows. Aucun compte IA n’est nécessaire pour ces tests. Depuis la racine d’une copie propre du dépôt, exécuter dans PowerShell

```powershell
npm ci --ignore-scripts
npm run build
npm test
$env:NODE_LICENSE = Join-Path $env:TEMP 'LICENSE-Node-24.20.0.txt'
Invoke-WebRequest https://raw.githubusercontent.com/nodejs/node/v24.20.0/LICENSE -OutFile $env:NODE_LICENSE
python scripts/build-installer.py
python scripts/smoke.py 'C:\Program Files\MuseScore 4\bin\MuseScore4.exe'
```

Le test du lanceur nécessite MuseScore Studio 4. Il exécute la version construite, vérifie l’annulation, les conflits, l’import, la lecture et le réexport de 96 notes, les deux profils fictifs et le retrait dans un répertoire temporaire. Il ne lance aucune conversation. Les tests de la [VM Windows](../.github/workflows/windows.yml) sont consultables dans Actions.

Pour utiliser le serveur directement depuis les sources, compiler puis initialiser les chemins sur une copie de travail dédiée.

```powershell
node demarrer.mjs 'C:\Program Files\MuseScore 4\bin\MuseScore4.exe' "$env:USERPROFILE\MuseScore MCP" --exercice
```

La commande affiche les paramètres MCP pour les deux clients. La configuration locale est dans `reglages.json`. Le serveur utilise le transport stdio. Les exemples sont des études synthétiques. Le programme distribué inclut uniquement l’étude simple. Les quatre autres servent aux tests.

## Composants

Le code original du connecteur est sous [licence MIT](../LICENSE). Les dépendances npm et Node.js conservent leurs licences. Les notices et sources du décodeur audio figurent dans [installer/Notices](../installer/Notices). Le dépôt ne contient ni MuseScore Studio, ni client IA, ni compte utilisateur.
