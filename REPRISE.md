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
0. Italien intégré à `main` le 30 décembre : **2.1.3 à construire et publier** (Mac Mini, accord de Valentin).
   Ensuite l'Antiope et la norme affichée à gauche de l'heure : voir `ANTIOPE.md`, branche `antiope`.
1. Essayer le décodage précis en capture réelle et sur un `.vbi` d'un autre testeur ; il reste des fautes sur les lignes faibles.
2. Essais manquants pour la 2.1.2 : USB-Live 2, Linux avec un vrai boîtier, capture dans l'app Mac.
3. Réextraire les anciens `.vbi` avec la 2.1.2.
4. Idée non décidée : mode remote (volet 7, bleu foncé).
