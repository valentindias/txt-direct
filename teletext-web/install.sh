#!/bin/zsh
# Ajoute le rendu « téléviseur » (CSS, JS, police Bedstead, sommaire) à un dossier HTML de vhs-teletext.
# Usage : teletext-web/install.sh dossier-html
set -e
SRC="${0:A:h}"; D="${1:?Usage : install.sh dossier-html}"
cp "$SRC"/{teletext-base.css,teletext.css,teletext-noscanlines.css,cssswitch.js,bedstead.otf} "$D"/
cd "$D"
P=(${(f)"$(ls *.html 2>/dev/null | grep -v '^index\.html$' | sed 's/\.html$//' | sort)"})
print -r -- "window.TT_PAGES = [$(printf '"%s",' $P | sed 's/,$//')];" > pages.js
{
  print -r -- '<!doctype html><html lang="fr"><head><meta charset="utf-8"><title>Télétexte — sommaire</title>'
  print -r -- '<link rel="stylesheet" href="teletext-base.css"><style>'
  print -r -- 'body{justify-content:flex-start;padding:6vh 16px;overflow:auto;font:15px/1.5 -apple-system,"Helvetica Neue",Arial,sans-serif;color:#c8c8d0}'
  print -r -- 'h1{font:400 28px "Bedstead",monospace;color:#ffff00;margin:0 0 .3em}p{margin:0 0 1.4em;color:#8a8a92}'
  print -r -- 'ul{list-style:none;padding:0;margin:0;display:grid;grid-template-columns:repeat(auto-fill,minmax(88px,1fr));gap:10px;width:min(720px,100%)}'
  print -r -- 'a{display:block;padding:12px 0;text-align:center;background:#000;border:1px solid #26262c;border-radius:6px;color:#00ffff;font:22px "Bedstead",monospace;text-decoration:none}'
  print -r -- 'a:hover,a:focus{border-color:#00ffff;outline:none}</style></head><body>'
  print -r -- "<h1>Télétexte</h1><p>${#P} pages décodées — ${D:A:t}</p><ul>"
  for p in $P; do print -r -- "<li><a href=\"$p.html\">$p</a></li>"; done
  print -r -- '</ul></body></html>'
} > index.html
echo "Rendu téléviseur installé dans $D (${#P} pages) → ouvrir $D/index.html"
