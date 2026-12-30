#!/bin/zsh
# Construit TXT-DIRECT pour Windows x64 depuis le Mac → dist/TXT-DIRECT-Windows-x64.zip
#   module de capture : ../native/vgbcapture.c compilé avec mingw-w64 + libusb statique (deps/libusb-win)
#   décodeur          : Python 3.12 autonome (deps/python-win) + modules Windows (deps/wheels) + vhs-teletext
#   interface         : app/ (Electron), empaquetée avec @electron/packager
set -e
W="${0:A:h}"; V="$W/.."
cd "$W"
B="$W/build"; R="$B/res"
rm -rf "$B" && mkdir -p "$R/bin" "$R/vgb/usblive2" "$R/decoder/site-packages"

# 1. Module de capture
x86_64-w64-mingw32-gcc -O2 -Wall -static -I deps/libusb-win/include/libusb-1.0 \
  -o "$R/bin/vgbcapture.exe" "$V/native/vgbcapture.c" deps/libusb-win/lib/libusb-1.0.a
python3 "$V/native/make_usblive2.py" >/dev/null
cp "$V"/native/{probe,input0,input1,start,video,startv,startav}.seq "$R/vgb/"
cp "$V"/native/usblive2/*.seq "$R/vgb/usblive2/"

# 2. Décodeur : Python allégé (sans Tk, IDLE, tests, pip, en-têtes)
rsync -a --exclude '/tcl' --exclude '/include' --exclude '/libs' --exclude '/Scripts' \
  --exclude '/Lib/tkinter' --exclude '/Lib/idlelib' --exclude '/Lib/test' --exclude '/Lib/turtledemo' \
  --exclude '/Lib/ensurepip' --exclude '/Lib/site-packages/pip*' --exclude '/DLLs/_tkinter.pyd' \
  --exclude '/DLLs/tcl86t.dll' --exclude '/DLLs/tk86t.dll' --exclude '/DLLs/_test*' --exclude '__pycache__' \
  deps/python-win/python/ "$R/decoder/python/"
for w in deps/wheels/*.whl; do unzip -q -o "$w" -d "$R/decoder/site-packages"; done
rsync -a --exclude '__pycache__' "$V/tt-venv/lib/python3.13/site-packages/teletext" "$R/decoder/site-packages/"
cp "$V"/vendor/teletext/{antiope,didon_assembly,didon_live}.py "$R/decoder/site-packages/teletext/"   # Antiope
find "$R/decoder/site-packages" -type d \( -name tests -o -name __pycache__ \) -prune -exec rm -rf {} +   # tests de numpy/scipy inutiles
cp decoder/run_{teletext,antiope}.py "$R/decoder/"
mkdir -p "$R/teletext-web"
cp "$V"/teletext-web/{teletext-base.css,teletext.css,teletext-noscanlines.css,cssswitch.js,bedstead.otf} "$R/teletext-web/"

# 3. Icône (ICO à images PNG) à partir de celle de l'app Mac
mkdir -p "$B/icon"
for s in 16 32 48 64 128 256; do sips -z $s $s "$W/icon-1024.png" --out "$B/icon/$s.png" >/dev/null; done
python3 - "$B/icon" "$W/app/icon.ico" <<'PY'
import struct, sys, os
d, out = sys.argv[1], sys.argv[2]
sizes = [16, 32, 48, 64, 128, 256]
data = [open(os.path.join(d, f"{s}.png"), "rb").read() for s in sizes]
head = struct.pack("<HHH", 0, 1, len(sizes)); off = 6 + 16 * len(sizes); ent = b""
for s, b in zip(sizes, data):
    ent += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(b), off); off += len(b)
open(out, "wb").write(head + ent + b"".join(data))
PY
cp "$B/icon/256.png" "$W/app/icon.png"
cp "$V/teletext-web/bedstead.otf" "$W/app/"
rm -rf "$W/app/mdt-panel" && cp -R "$V/mdt-panel" "$W/app/mdt-panel" && cp "$V/teletext-web/bedstead.otf" "$W/app/mdt-panel/"   # onglet MDT

# 4. Application Electron pour Windows
cd "$W/app"
npx --yes @electron/packager@20 . TXT-DIRECT --platform=win32 --arch=x64 --out="$B/pkg" --overwrite \
  --icon=icon.ico --extra-resource="$R" --asar --app-copyright="TXT-DIRECT" \
  --win32metadata.CompanyName="TXT-DIRECT" --win32metadata.FileDescription="TXT-DIRECT" \
  --ignore='^/node_modules' --ignore='\.sh$' >/dev/null
cd "$W"
cp LISEZMOI.txt "$B/pkg/TXT-DIRECT-win32-x64/"
mkdir -p dist && rm -f dist/TXT-DIRECT-Windows-x64.zip
(cd "$B/pkg" && mv TXT-DIRECT-win32-x64 TXT-DIRECT && zip -qr -9 "$W/dist/TXT-DIRECT-Windows-x64.zip" TXT-DIRECT)
ls -la dist/TXT-DIRECT-Windows-x64.zip
