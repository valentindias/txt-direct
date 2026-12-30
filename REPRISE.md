# Point de reprise — 30 décembre 2026

Version publiée : **2.1.3** (Mac, Windows, Linux), le 30 décembre. `main` est à jour, rien en attente.
Bouton « Grabar » : corrigé, ticket n° 1 fermé, mais jamais essayé avec un vrai boîtier.
Les fichiers de la 2.1.2 ont été remplacés le 25 décembre au soir, sans changer de numéro : la nouvelle version se
reconnaît à la case « Décodage précis du télétexte » (onglet 5, Windows et Linux).

## Reprendre sur un autre Mac
```sh
git clone https://github.com/valentindias/txt-direct.git && cd txt-direct
brew install python@3.13 && ./setup-decoder.sh      # recrée tt-venv/ (décodeur)
```
- Cela suffit pour décoder et travailler sur le décodeur. Pour compiler l'app Mac, voir « Compiler » dans `README.md`
  (libusb, SDK NDI, `python-standalone/`).
- `windows/deps/` et `linux/deps/` ne sont pas dans Git : les versions Windows et Linux se construisent
  sur le Mac d'origine, ou après avoir recopié ces dossiers.
- Avant de changer d'ordinateur : `git push`. En arrivant : `git pull`, puis `./setup-decoder.sh`.
- **Piège** : les scripts de construction prennent le décodeur dans `tt-venv/`, pas dans `vendor/teletext/`.
  Modifier `vendor/`, puis relancer `./setup-decoder.sh`.

## Dernière correction (2.1.2)
Selon l'installation, la salve de synchronisation peut être déjà commencée au premier échantillon de la ligne.
`find_start()` (`vbi/line.py`) prenait alors la ligne pour du bruit et la rejetait, mais acceptait une ligne de mire
(paquets parasites `2f02`). Remède : `line_pad` = 32 échantillons noirs avant la ligne et `line_start_range` (8, 92)
dans `vbi/config.py`. Même extrait réel de 400 images : 2 280 → 10 545 paquets.

## Lettres fausses : décodage précis (2.1.2 remplacée)
L'ancien décodeur compare chaque caractère à des modèles appris sur un autre magnétoscope et une autre carte : il
confondait toujours les mêmes lettres (« e » lu « j », « s » lu « u »). `vbi/viterbi.py` cherche la suite de bits la plus
probable sur la ligne entière (Viterbi, parité et Hamming), avec une réponse du signal apprise pendant le décodage.
- Commande : `deconvolve -c cx231xx -M viterbi`. Sans carte graphique. Les apps l'utilisent d'office et reviennent à
  l'ancien décodeur (`-O`, puis `-C`) s'il ne démarre pas.
- Caractères faux dans les en-têtes : RTBF 9,6 → 0,25 % ; TV1 3,0 → 1,0 % ; ZDF 14,9 → 2,5 %.
- À plusieurs processus, le résultat varie très légèrement d'un découpage à l'autre (chaque processus apprend de son côté).
- Lignes de mire écartées par l'absence de salve de synchronisation (`has_runin`).

## À faire
0. **Bouton « Grabar »** : attendre l'essai d'un testeur espagnol avec un vrai boîtier (2.1.3, deux captures de suite).
   S'il échoue, demander le journal (onglet 4) et rouvrir le ticket n° 1.
1. **Version suivante : branche `antiope`, lire `ANTIOPE.md`** (`git switch antiope`). La norme et le service reçus s'affichent
   déjà à gauche de l'heure (Mac, Windows, Linux) et peuvent sortir sans attendre l'Antiope. Accord de Valentin avant de publier.
2. Antiope : il faut une vraie capture `.vbi` d'une chaîne française des années 80 avant d'intégrer le décodeur à l'app.
3. Proposé, pas décidé : ajouter RTBF et TV1 (`tt-TV1`) aux services reconnus.
4. Faire relire l'italien par un italophone.
5. Essais manquants pour la 2.1.3 : USB-Live 2, Linux avec un vrai boîtier, capture dans l'app Mac.
6. Essayer le décodage précis en capture réelle et sur un `.vbi` d'un autre testeur ; il reste des fautes sur les lignes faibles.
7. Réextraire les anciens `.vbi` avec la 2.1.2 ou une version plus récente.
8. Idée non décidée : mode remote (volet 7, bleu foncé).

## Construire et publier (fait ainsi pour la 2.1.3)
- Construire sur le Mac Mini (`~/vm/vgb100`) : `app/build.sh`, `windows/build-win.sh`, `linux/build-linux.sh`. Les versions
  Windows et Linux écrivent toutes deux dans `windows/app/` : ne pas les lancer en même temps dans la même copie.
- Fichiers de la 2.1.3 : `~/vm/TXT-DIRECT-2.1.3/` sur le Mac Mini.
- Par SSH, `gh` n'a pas pu s'identifier sur le Mac Mini : vérifier `gh auth status` dans son Terminal avant de publier.
