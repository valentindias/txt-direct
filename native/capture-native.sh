#!/bin/zsh
# Capture VBI native en ligne de commande (sans l'app) → fichier .vbi
# Usage : ./capture-native.sh [nom] [durée en s, 0 = jusqu'à Ctrl-C] [entrée 0=composite 1=S-Vidéo]
cd "${0:A:h}"
nom=${1:-cassette-$(date +%Y%m%d-%H%M)}; dest=~/Movies/Teletexte; mkdir -p $dest
./vgbcapture . ${3:-0} ${2:-0} > "$dest/$nom.vbi" && echo "Terminé : $dest/$nom.vbi"
