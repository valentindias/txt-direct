# Point de reprise — 31 décembre 2026

Version du code : **2.2.1** : télétexte et Antiope lus ensemble, onglet MDT corrigé (publication : voir `gh release list`). Lire `ANTIOPE.md`.
La branche `antiope` est réunie à `main`. Les releases 2.1.1 à 2.1.3 ont été retirées de GitHub, leurs étiquettes restent.
Bouton « Grabar » : validé le 30 décembre sous Windows avec un vrai VGB100 (deux captures de suite).
Les fichiers de la 2.1.2 ont été remplacés le 25 décembre au soir, sans changer de numéro : la nouvelle version se
reconnaît à la case « Décodage précis du télétexte » (onglet 5, Windows et Linux).

Windows n'est plus présenté comme une version d'essai (zip remplacé juste après la publication) ; Linux l'est toujours.
Ménage du 31 décembre : plus aucune ancienne version sur le Mac Mini, elles se reconstruisent depuis leur étiquette.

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
0. **2.2.1** : essayer le double décodage avec un vrai boîtier sous Windows (fait seulement avec un faux boîtier, interface lancée sur Mac) ; retours des testeurs (Windows, USB-Live 2).
1. Antiope : trier aussi les pages provisoires affichées pendant l'enregistrement ; réduire les lettres fausses.
2. Linux : essayer la 2.2.0 avec un vrai boîtier (interface et extraction Antiope vues dans la VM seulement).
3. Proposé, pas décidé : ajouter RTBF et TV1 (`tt-TV1`) aux services reconnus.
4. Faire relire l'italien par un italophone.
5. Essais manquants pour la 2.2.0 : USB-Live 2, Linux avec un vrai boîtier, retour SECAM → PAL pendant une capture.
6. Essayer le décodage précis en capture réelle et sur un `.vbi` d'un autre testeur ; il reste des fautes sur les lignes faibles.
7. Réextraire les anciens `.vbi` avec la 2.1.2 ou une version plus récente.
8. Idée non décidée : mode remote (volet 7, bleu foncé).

## Construire et publier (fait ainsi pour la 2.2.0)
- Construire sur le Mac Mini (`~/vm/vgb100`) : `app/build.sh`, `windows/build-win.sh`, `linux/build-linux.sh`. Les versions
  Windows et Linux écrivent toutes deux dans `windows/app/` : ne pas les lancer en même temps dans la même copie.
- Pour les construire ensemble : une copie du dépôt et un `TMPDIR` chacune, avec `windows/app/node_modules` copié et des liens
  vers `tt-venv`, `windows/deps` et `linux/deps`.
- Numéro de version : `app/build.sh`, `windows/app/package.json` et `package-lock.json`, `README.md`.
- Fichiers de chaque version : `~/vm/TXT-DIRECT-<version>/` sur le Mac Mini.
- Par SSH, `gh` n'a pas pu s'identifier sur le Mac Mini : vérifier `gh auth status` dans son Terminal avant de publier.
