<div align="center">
  <img src="Resources/Katchik.png" width="112" alt="Logo de Katchik" />
  <h1>Katchik</h1>
  <p><strong>Capture d’écran, annotations et vidéos sur macOS.</strong></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-302b32?logo=apple&logoColor=white" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-f05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-327a62" alt="Licence MIT" /></a>
  </p>
</div>

Katchik est un outil natif léger pour capturer une fenêtre ou une zone, annoter l’image et enregistrer l’écran en vidéo. Les raccourcis ouvrent directement le cadrage. La capture annotable apparaît ensuite dans le même éditeur que les vidéos.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/accueil.png" alt="Accueil de Katchik avec les raccourcis de capture" />
      <sub>Un raccourci pour cadrer, annoter ou copier.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/reglages.png" alt="Fenêtre Réglages de Katchik avec les sections Vidéo et Historique" />
      <sub>La vidéo et l’historique sur un seul écran.</sub>
    </td>
  </tr>
</table>

## Capturer

Quand le pointeur survole une fenêtre ou une zone reconnue, Katchik en affiche le contour. Un clic bref la choisit. Un clic maintenu avec glisser dessine une zone libre. Sur le bureau, un clic choisit l’écran. **Échap** annule le cadrage.

| Action | Raccourci initial |
| --- | --- |
| Capturer et annoter | ⌃⇧A |
| Capturer et copier | ⌃⇧C |
| Filmer une zone | ⌃⇧R |

Sur l’**Accueil**, cliquez sur le raccourci d’une action pour le modifier.

## Annoter

Écrivez du texte ou dessinez un rectangle, un ovale ou une flèche. Le texte accepte plusieurs polices et tailles, avec gras, italique, soulignement et barré. **Surligneur** trace un trait translucide à main levée. **Flou** s’applique à la zone d’image délimitée en glissant.

La barre sous les outils regroupe la couleur, **Annuler** et **Rétablir**. Un curseur règle l’épaisseur des flèches, rectangles et ovales, le rayon du flou ou l’opacité du surligneur. Pour une **Étape**, choisissez le diamètre et la couleur du cercle, ainsi que la couleur du numéro. **Auto** adapte le numéro au fond du cercle.

Réglez l’outil avant de dessiner ou cliquez sur une annotation avec **Sélection** pour la modifier. Le résultat apparaît pendant le glissement du curseur et **⌘Z** annule le réglage en un seul geste.

Cliquez avec **Étape** pour poser un numéro cerclé. Tapez aussitôt pour écrire une légende à côté du numéro, puis validez avec **Entrée**. Un autre clic pose le numéro suivant. Chaque image commence à 1. Les numéros se suivent automatiquement après la suppression d’une étape.

Pour légender une étape déjà posée, cliquez sur son numéro avec **Sélection** et commencez à écrire. L’éditeur active **Texte** dès la première lettre. Le numéro et sa légende se déplacent ensemble. Double-cliquez sur le texte pour le modifier. Un clic droit sur l’un des deux permet de **Dissocier la légende**. Pour rattacher un texte existant, sélectionnez-le avec l’étape puis choisissez **Lier la légende à l’étape** par clic droit.

Sélectionnez une annotation pour la déplacer, la redimensionner ou la supprimer. Pour en choisir plusieurs, glissez depuis une zone vide ou faites **Maj-clic** sur chacune. Glissez ensuite le groupe pour le déplacer, ou appuyez sur **⌫** pour le supprimer. **⌘Z** annule le geste entier. Les poignées d’une flèche permettent d’ajuster ses deux extrémités.

Avec **Recadrer**, tracez un nouveau cadre ou ajustez ses poignées. **Entrée** applique le cadre, **Échap** annule. Le presse-papiers, le PNG et les vignettes utilisent le cadrage choisi. Pour récupérer les marges et leurs annotations, rouvrez **Recadrer**, choisissez **Cadre original**, puis **Appliquer**.

**Copier** place l’image annotée dans le presse-papiers. **Enregistrer** crée un PNG dans Téléchargements.

## Enregistrer et découper des vidéos

La roue dentée de l’accueil, le menu **Réglages…** et **⌘,** ouvrent les réglages de Katchik. Dans **Vidéo**, choisissez la fréquence d’images, la résolution, le format MOV ou MP4, le codec H.264 ou HEVC, le micro et le son du Mac avant la prise. Après l’enregistrement, Katchik ouvre la vidéo dans le lecteur intégré.

Pendant la prise, cliquez sur l’icône de Katchik dans la barre des menus, puis sur **Mettre la vidéo en pause**. Le chronomètre se fige et la capture de l’écran et du son s’interrompt. **Reprendre la vidéo** continue dans le même fichier. **Arrêter la vidéo** fonctionne aussi pendant une pause.

Dans **Découper**, déplacez une ou deux poignées pour délimiter le passage. **Garder l’extrait** conserve ce qui se trouve entre les poignées. **Retirer le passage** conserve ce qui se trouve en dehors. La durée finale se met à jour à chaque changement. **Aperçu** lit le résultat. **Enregistrer une copie** ajoute la vidéo découpée à Téléchargements et à l’historique, à côté de l’original.

## Retrouver ses captures

Le bandeau **Captures récentes**, au bas de l’éditeur, affiche jusqu’à douze vignettes, dont celle de la capture ouverte. **Tout voir**, à côté du titre du bandeau, ouvre la galerie complète. Le bouton **Accueil**, à droite, ramène au choix du type de capture.

Un clic sur l’icône de Katchik dans la barre des menus donne accès à **Accueil**, puis à **Historique des captures…**. Le bouton **Accueil** de la galerie, de l’éditeur et des réglages permet de choisir une nouvelle capture. Le raccourci **⌘N** ouvre aussi l’accueil depuis Katchik.

**⌘F** ouvre la recherche dans l’historique. Tapez un ou plusieurs mots du titre ou des annotations, puis choisissez **Tout**, **Photos** ou **Vidéos**. Un clic droit sur une vignette de la galerie permet de **Modifier le titre…**. Le nom du fichier vidéo et celui des nouveaux PNG importés peuvent aussi servir à la recherche.

Dans la galerie comme dans le bandeau, survolez une vignette pour afficher l’épingle en haut à gauche et la croix de suppression en haut à droite. L’épingle pleine reste visible sur les captures épinglées. Elles se retrouvent dans la section **Épinglées** en haut de la galerie. Un clic droit dans la galerie permet aussi de copier la capture ou de l’afficher dans le Finder.

La croix demande confirmation avant de retirer la capture de l’historique. Pour une photo, l’original archivé et ses annotations vont dans la corbeille du Mac. Un PNG enregistré dans Téléchargements est une copie indépendante. Pour une vidéo, le fichier vidéo lui-même va dans la corbeille. Vous pouvez les récupérer depuis le Finder.

Cochez **Ne plus demander** au moment de confirmer une suppression pour désactiver la question. Pour la réactiver, cochez **Demander confirmation quand je supprime une capture** dans **Réglages › Historique**. La roue dentée de la galerie ouvre directement cette section.

Dans **Réglages › Historique**, choisissez le nombre maximal de captures à conserver ou **Illimité**. Par défaut, les photos et vidéos partagent 200 places, épingles comprises. Lors d’un nouvel ajout, les captures les plus anciennes vont à la corbeille. Si une nouvelle limite impose une suppression immédiate, Katchik indique toujours le nombre de photos et de vidéos concernées et vous demande de confirmer.

## Compatibilité

| macOS | Fonctionnalités |
| --- | --- |
| 14 ou ultérieur | Captures d’écran, annotations, historique |
| 15 ou ultérieur | Enregistrement vidéo |

Les captures utilisent l’accès système à l’enregistrement de l’écran. Le micro ne demande une autorisation que lorsqu’il est activé pour une prise vidéo.

## Compiler sur Mac

Il faut un Mac, Xcode avec Swift 5.9 ou ultérieur et les outils de ligne de commande Apple.

    git clone https://github.com/mberthelier94/katchik.git
    cd katchik
    ./build.sh

Le script compile et installe **Katchik.app** dans ~/Applications. Au premier build, il télécharge la version épinglée et vérifiée de l’outil de signature, puis crée une identité locale conservée hors du dépôt. Aucune identité ni clé privée n’est publiée avec le code.

Pour compiler sans installer l’application, lancez **swift build**. Pour les tests automatisés :

    swift test --scratch-path "$HOME/Library/Caches/fr.lumafr.declic/swiftpm"

## Confidentialité

Les captures, vidéos, annotations et aperçus de l’historique sont traités sur le Mac. Katchik ne demande pas de compte et n’envoie pas les captures vers un service en ligne.

## Licence

Katchik est distribué sous licence [MIT](LICENSE).
