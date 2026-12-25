#!/bin/zsh
# Recrée l'environnement du décodeur (tt-venv/) sur un nouveau Mac, à partir de vendor/teletext.
# À relancer aussi après un « git pull » qui a modifié vendor/teletext : les scripts de
# construction copient le décodeur depuis tt-venv, pas depuis vendor.
# Prérequis : Python 3.13 (brew install python@3.13), ou PYTHON=/chemin/vers/python3.13
set -e
cd "${0:A:h}"
PY="${PYTHON:-$(command -v python3.13 || true)}"
[ -n "$PY" ] || { echo "Python 3.13 introuvable : brew install python@3.13"; exit 1; }
[ -x tt-venv/bin/python ] || "$PY" -m venv tt-venv
tt-venv/bin/python -m pip install -q -r requirements-decoder.txt
SP=$(tt-venv/bin/python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')
rsync -a --exclude __pycache__ vendor/teletext/ "$SP/teletext/"
tt-venv/bin/python -c 'from teletext.vbi.config import Config; c = Config("cx231xx"); print("Décodeur prêt, line_pad =", c.line_pad)'
