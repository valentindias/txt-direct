# Point de reprise — 25 décembre 2026

Version publiée : **2.1.2** (Mac, Windows, Linux). `main` est à jour, rien en attente.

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

## À faire
1. **Lettres encore fausses**, toujours les mêmes : « e » lu « j », « s » lu « u » ou « w » (« wam » pour « sam »).
   Déjà essayé sans gain net : décalage `extra_roll` de -6 à +6, modèle `betamax`, mode `slice`.
   À étudier sur de vrais `.vbi`. Mesure : `tt-venv/bin/python tools/analyse_t42.py capture.t42`.
2. Essais manquants pour la 2.1.2 : USB-Live 2, Linux avec un vrai boîtier, capture dans l'app Mac.
3. Réextraire les anciens `.vbi` avec la 2.1.2.
4. Idée non décidée : mode remote (volet 7, bleu foncé).
