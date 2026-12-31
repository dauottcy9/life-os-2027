# Life OS 2027

Ton planning, tes projets, tes habitudes et ton budget dans un seul fichier HTML. Utilise-le hors ligne, en français, en darija marocaine, en anglais, en espagnol ou en italien.

**[Télécharger Life OS pour le navigateur](https://github.com/yyovdisiz-droid/life-os-2027/releases/latest/download/Life-OS-2027.html)** · [Télécharger le projet complet](https://github.com/yyovdisiz-droid/life-os-2027/archive/refs/heads/main.zip) · [Installer sur Mac](mac/README.md) · [Installer sur iPad](ipad/README.md)

![Démo de Life OS avec le programme du jour, les tâches, la séance, la lecture et le suivi de l’eau](docs/accueil.jpg)

## Commencer

1. Télécharge le fichier **Life-OS-2027.html** sur ton ordinateur et ouvre-le dans le navigateur. Si tu as téléchargé le projet complet, décompresse le ZIP et ouvre **index.html**.
2. Choisis ta langue à côté du globe. Saisis ton prénom et clique sur **Commencer**, ou clique sur **Explorer la démo** pour découvrir 61 jours de données fictives.
3. Dans **Aujourd’hui**, écris « Réunion demain à 14 h 30 ». Vérifie l’aperçu, puis ajoute la réunion. Pour une modification directe, ouvre **Nova**.

Le profil personnel et la démo ont chacun leur agenda. **Quitter la démo** te ramène à ton profil. Les exemples sont rédigés en français. Changer la langue de l’interface conserve les textes déjà saisis.

## بالدارجة المغربية

<div dir="rtl">

حمّل الملف ديال Life OS وحلّو فالمتصفّح ديالك. من حدّ علامة الكرة الأرضية اختار «الدارجة المغربية». كتب سميتك وضغط على «بدا». إلا بغيتي تشوف كيفاش خدام قبل ما تبدا، جرّب النسخة التجريبية. المعلومات ديالها كيبقاو بوحدهم.

حلّ نوفا وكتب «شنو عندي اليوم؟» ولا «زيد مهمة نحط هاد الفيديو غدا مع ستة ديال العشية». نوفا كتسجّل التغييرات دغيا. إلا بغيتي ترجع فآخر تغيير، كتب «تراجع».

قبل ما تبدّل الجهاز ولا تمسح المعطيات ديال المتصفّح، دخل للإعدادات ونزّل نسخة احتياطية.

</div>

## Essayer Nova

| Demande | Résultat |
| --- | --- |
| « شنو عندي اليوم؟ » | Un résumé de ta journée en darija |
| « Où en est le projet Atlas ? » | Dans la démo, les étapes réalisées et l’avancement du projet |
| « Ajoute une tâche, publier cette vidéo demain à 18 h » | Une nouvelle tâche dans le planning |
| « Décale Publier cette vidéo à 19 h » | Un nouvel horaire pour cette tâche |
| « Annule » ou « تراجع » | Retour sur la dernière modification récente de Nova |
| « Ajoute une dépense de 18 euros pour le déjeuner » | Une dépense dans le budget en euros |

Nova applique directement les commandes claires. L’annulation reste disponible dix minutes dans la session si les données concernées n’ont pas changé. Sur iPad, tout le monde à portée du micro peut donner une commande. Coupe la veille quand tu souhaites préserver ta vie privée.

## Choisir sa version

| Fonction | Navigateur et Mac | iPad |
| --- | --- | --- |
| Planning, projets, bilan de la semaine, objectifs, journal et proches | Oui | Oui |
| Entraînement, repas, eau, sommeil, compléments, lecture et budget | Oui | Oui |
| Nova par écrit, commandes locales en français et en darija | Oui | Oui |
| « Salut Nova » au premier plan | — | Reconnaissance locale du mot d’appel |
| Conversations libres, dictée bilingue et voix OpenAI | — | Clé API personnelle, frais possibles |
| Actualités et Gmail | — | Connexion requise, client OAuth personnel pour Gmail |

<details>
<summary>Aperçus des projets et de la version mobile en darija</summary>

![Projets et étapes de la démo](docs/projets.jpg)

<img src="docs/darija.jpg" alt="Accueil de la démo en darija sur mobile" width="320">

</details>

## Sauvegarder ses données

Les données restent sur ton appareil, dans le navigateur ou l’application utilisée. Il n’y a pas de synchronisation automatique. Avant de déplacer ou renommer le fichier, de vider les données du navigateur ou de changer d’appareil, utilise **Réglages → Télécharger une sauvegarde**. Garde le JSON en lieu sûr. **Restaurer une sauvegarde** remplace les données du profil ouvert.

La dictée facultative de la barre de saisie du navigateur utilise son service vocal, qui peut transmettre l’audio à un fournisseur externe. Sur iPad, les fonctions OpenAI envoient les demandes vocales après activation, le contexte des questions libres et le texte à lire, y compris les extraits privés demandés. L’envoi d’un mail nécessite une confirmation tactile. [Configuration et confidentialité sur iPad](ipad/README.md)

## Personnaliser Life OS

Fais une copie de **index.html** et ouvre-la dans ton éditeur. Tu peux aussi transmettre cette copie à ChatGPT ou Claude en demandant par exemple « Je rentre à 19 h. Ajoute trois séances de vingt minutes par semaine, avec une case à cocher et un bilan le dimanche. Garde les cinq langues et le fonctionnement hors ligne. » Conserve tes sauvegardes et tes clés API pour toi.

Les trois versions partagent le même **index.html**. Pour lancer les tests locaux, utilise Node.js 20 ou plus récent depuis la racine du projet.

```bash
node --test tests/*.test.cjs
```

## Crédits

Cette édition adapte le fichier HTML Life OS 2027 d’origine. Elle ajoute notamment la localisation en cinq langues, des projets liés au planning, un bilan hebdomadaire, la démo, Nova et les versions Mac et iPad.

- Photo de [Jeferson Argueta sur Unsplash](https://unsplash.com/photos/IE_AugDQfI4).
- Dessins musculaires de [react-native-body-highlighter](https://github.com/HichamELBSI/react-native-body-highlighter), © 2022 ELABBASSI Hicham, [licence MIT](docs/licenses/muscles-MIT.txt).
- Polices [Archivo](docs/licenses/Archivo-OFL.txt) et [Newsreader](docs/licenses/Newsreader-OFL.txt), sous SIL Open Font License 1.1.

Ces notices concernent les ressources indiquées. Aucune licence générale supplémentaire n’est attribuée au projet.
