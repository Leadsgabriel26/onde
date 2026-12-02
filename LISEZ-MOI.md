# Onde pour iPhone — projet Xcode

## Ouvrir et lancer
1. Dézippe le dossier, puis double-clique sur **Onde.xcodeproj** (Xcode 16 ou plus récent).
2. Clique sur le projet **Onde** dans la colonne de gauche, onglet **Signing & Capabilities** :
   - **Team** : choisis ton compte Apple ;
   - si Xcode râle sur l'identifiant, change **Bundle Identifier** (ex. `com.gabriel.onde`).
3. Branche ton iPhone, choisis-le en haut de la fenêtre, puis appuie sur ▶ (Cmd + R).
4. Première fois sur l'iPhone : Réglages › Général › VPN et gestion de l'appareil › fais confiance à ton compte développeur.

## Contenu
- `Onde/Core` : catalogue (API.swift + Parser.swift, préchargement des flux), lecteur audio (Player.swift, AVQueuePlayer sans blanc),
  paroles (Lyrics.swift), images + palette des pochettes (Artwork.swift), cache disque (Cache.swift),
  goûts de l'utilisateur (Taste.swift), accueil « Pour toi » (ForYou.swift), pilote de test DEBUG (Autotest.swift).
- `Onde/UI` : design (Theme.swift), accueil « Pour toi », recherche, artiste, album/playlist, onboarding, lecteur plein écran, paroles, file.

## Mesures
La console Xcode affiche des lignes `⏱ [Onde]` : temps appui → premier son, blanc entre deux titres, lancement.

## Important
Les flux audio sont refusés (« Sign in to confirm you're not a bot ») quand la connexion passe par un VPN.
- `Info.plist` : lecture en arrière-plan activée.

## Si Xcode affiche des erreurs
Copie-colle le message d'erreur (avec le nom du fichier et la ligne) à Claude.
