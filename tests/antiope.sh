#!/bin/zsh
# Essais du décodeur Antiope. Python : tt-venv/ s'il existe, sinon celui livré dans TXT-DIRECT.app.
# Dossier de sortie en argument (facultatif).
R="${0:A:h}/.."; T=${1:-$(mktemp -d)}; mkdir -p "$T"
export PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$R/vendor"
if [[ -x "$R/tt-venv/bin/python3" ]]; then P="$R/tt-venv/bin/python3"
else
  for A in ~/Applications /Applications; do D="$A/TXT-DIRECT.app/Contents/Resources/decoder"; [[ -d "$D" ]] && break; done
  P="$D/python/bin/python3"; PYTHONPATH+=":$D/site-packages"
fi
"$P" "${0:A:h}/antiope.py" "$T"; r=$?
echo "Résultats : $T"; exit $r
