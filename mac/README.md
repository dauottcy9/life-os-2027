# Life OS 2027 sur Mac

L’application affiche le fichier `index.html` du dépôt dans une fenêtre native AppKit et WebKit. Elle conserve ses données localement, séparément du navigateur et de l’iPad. Les fonctions natives de Nova pour iPad restent propres à cette version mobile.

## Compiler

Utilise un Mac sous macOS 14 ou plus récent avec les outils de développement Xcode et Swift 5.9 ou plus récent. Si nécessaire, installe les outils avec `xcode-select --install`.

Depuis la racine du dépôt, exécute la commande suivante.

```bash
bash mac/build.sh
```

Le script construit l’icône et crée **`mac/build/Life OS 2027.app`** pour l’architecture du Mac. Aucun compte développeur ni certificat personnel n’est nécessaire. La compilation laisse l’app fermée.

## Utiliser

Dans le Finder, déplace l’app vers Applications, ouvre-la puis fais glisser son icône dans le Dock. Utilise **⌘ S** pour exporter une sauvegarde JSON et **⌘ ,** pour ouvrir les réglages.

Après une modification de `index.html`, exporte une sauvegarde, quitte l’app, recompile et remplace la copie dans Applications. Garde tes sauvegardes personnelles en dehors du dépôt.
