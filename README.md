# Volti

Lecteur de partitions gratuit pour iPad : lire, annoter au stylet, préparer des setlists, tourner les pages à la pédale. Le nom vient de *volti subito*, « tourne vite ».

> Deuxième version, essayée seulement sur un iPad simulé. À vérifier sur un vrai iPad : Apple Pencil, pédale, micro, caméra.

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

## Façons de lire

- **Demi-page** : la coupure se place seule entre deux systèmes. Tu peux la régler dans Affichage.
- **Défilement** : la pédale s'arrête toujours au début d'un système.
- **Ruban** : tous les systèmes bout à bout, en grand, sans tourner de page. Il faut des portées bien visibles ; sinon la page entière s'affiche.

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

Ces codes et liens donnent accès à ta bibliothèque : ne les publie pas.

## Pour les développeurs

- `Volti/Core` : logique sans interface, testée à part.
- `Serveur` : Worker Cloudflare, `npm test`.
- `.github/mac/tour.sh` : types, construction, tests, captures et IPA non signé.
