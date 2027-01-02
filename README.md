# Volti

Lecteur de partitions gratuit pour iPad : lire, annoter au stylet, préparer des setlists, tourner les pages à la pédale. Le nom vient de *volti subito*, « tourne vite ».

> Version 3.1, essayée seulement sur un iPad simulé. À vérifier sur un vrai iPad : Apple Pencil, pédale, micro, caméra, MIDI, iPad reliés.

Le fichier à installer est `resultats/Volti.ipa`.

## Installer sur l'iPad depuis Windows

Il faut un identifiant Apple gratuit, un câble et [Sideloadly](https://sideloadly.io).

1. Installe Sideloadly sur le PC, puis branche l'iPad et accepte « Se fier à cet ordinateur ».
2. Glisse `Volti.ipa` dans Sideloadly, entre ton identifiant Apple et clique sur Start.
3. Sur l'iPad, ouvre Réglages, Général, VPN et gestion de l'appareil. Touche ton identifiant, puis « Faire confiance ».
4. Si l'iPad le demande, active le mode développeur dans Réglages, Confidentialité et sécurité.

**Avec un compte gratuit, l'app cesse de s'ouvrir au bout de 7 jours.** Laisse le renouvellement automatique de Sideloadly activé, avec le PC allumé et sur le même Wi-Fi que l'iPad. Tes partitions restent en place. Ne supprime pas l'app pour la renouveler : cela les effacerait.

Un proche peut l'installer de la même façon, avec son ordinateur et son identifiant Apple.

## Pédale Bluetooth

Relie-la dans Réglages, Bluetooth. Si elle a plusieurs modes, choisis **flèches gauche et droite** : c'est celui qui a été vérifié. Les touches se changent dans Volti, Réglages, Tourner sans les mains.

## Mettre tes partitions

Dans Volti, touche **+** puis **Depuis un ordinateur…** :

- **En Wi-Fi** : ouvre sur le PC l'adresse affichée, tape le code et glisse tes PDF.
- **Par câble USB** : dépose-les dans Volti avec Appareils Apple ou iTunes.

### Partitions MuseScore, avec la musique qui suit

Télécharge le dossier `PC` et double-clique sur **MuseScore vers Volti.cmd**. Pour chaque `.mscz`, il demande à ton MuseScore le PDF, le son et la place de chaque mesure, et range le tout dans un fichier `.volti`. Tes originaux ne sont jamais modifiés.

Glisse ces fichiers `.volti` vers l'iPad comme des PDF. Le bouton ▶ apparaît alors en haut du lecteur :

- la mesure jouée s'éclaire et les pages tournent seules, reprises comprises ;
- un appui long sur une mesure fait partir la musique de là ;
- la petite barre règle la vitesse, répète la ligne en cours ou coupe le son (les pages suivent quand même).

Une partition corrigée remplace l'ancienne et garde tes annotations. Elles ne se déplacent pas si la mise en page change.

Avec la synchronisation, colle le lien de dépôt quand le script le demande : tout arrive seul sur l'iPad.

## Suivre au métronome, avec n'importe quel PDF

Touche ▶ en haut du lecteur. Volti trouve les barres de mesure dans le PDF, compte une mesure pour rien, puis éclaire chaque mesure et tourne les pages au tempo.

- Un appui long sur une mesure y reprend, sur le prochain premier temps.
- Les barres de reprise sont jouées, 1re et 2e fois comprises. Sur une photocopie pâle ou de travers, il arrive qu'une reprise soit manquée : tu peux alors couper les reprises dans le même panneau.
- Da capo, dal segno et coda ne sont pas reconnus.
- Dans le panneau du métronome : tempo, décompte, clics pendant le morceau ou seulement avant.
- Si une page est mal lue, corrige son nombre de mesures au même endroit.
- Un changement de mesure en cours de morceau n'est pas reconnu : tous les temps sont comptés comme au début.

## Recueils

- Le sommaire d'un PDF devient des signets à l'import, et chaque morceau se trouve par la recherche.
- Sans sommaire, importe un index (CSV ou texte : titre et numéro de page) dans Pages, Signets. Règle le décalage si les numéros imprimés ne suivent pas ceux du PDF.
- Un signet peut devenir une partition à part. À l'inverse, sélectionne plusieurs partitions pour les fusionner.

## Relier des iPad

Outils, **Relier des iPad** : l'un dirige, les autres ouvrent la même partition et tournent avec lui, sans Internet. Côte à côte, deux iPad peuvent former un livre ouvert. Une partition absente est envoyée par l'iPad qui dirige.

## Façons de lire

- **Demi-page** : la coupure se place seule entre deux systèmes. Tu peux la régler dans Affichage.
- **Défilement** : la pédale s'arrête toujours au début d'un système.
- **Ruban** : tous les systèmes bout à bout, en grand, sans tourner de page. Il faut des portées bien visibles ; sinon la page entière s'affiche.

## Corbeille

Une partition supprimée reste 30 jours dans la corbeille, avec ses annotations.

## MIDI

Réglages, MIDI : associe une touche ou une pédale à une action. Dans la fiche d'une partition, un numéro de programme choisit le son du clavier à l'ouverture.

## Mon travail

Volti compte le temps passé partition ouverte, app au premier plan. Ces minutes restent sur chaque iPad, elles ne se synchronisent pas.

## Synchroniser plusieurs iPad (facultatif)

Volti marche entièrement sans. Pour synchroniser, il faut un compte Cloudflare gratuit et [Node.js](https://nodejs.org) sur le PC. Dans le dossier `Serveur` :

```
npm install
npx wrangler login
npm run deploy
```

La dernière commande affiche l'adresse du serveur. Colle-la dans Volti, Réglages, Synchronisation. Fais-le tout de suite : **le premier appareil relié devient le propriétaire.**

Ensuite, dans le même écran :

- **Relier un autre appareil…** affiche un code à scanner avec ton second iPad.
- **Ouvrir une bibliothèque pour un proche…** crée un espace séparé du tien.

Partitions, annotations, setlists et tampons personnels se retrouvent alors sur tous les iPad. Si deux personnes annotent la même page en même temps, les traits des deux sont gardés.

Ces codes et liens donnent accès à ta bibliothèque : ne les publie pas.

## Pour les développeurs

- `Volti/Core` : logique sans interface, testée à part.
- `Serveur` : Worker Cloudflare, `npm test`.
- `.github/mac/tour.sh` : types, construction, tests, captures et IPA non signé.
