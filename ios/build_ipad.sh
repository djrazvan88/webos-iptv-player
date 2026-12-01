#!/bin/bash
# Build e installazione di IPTV per iPad (guscio WKWebView attorno alla build del fork).
#  1) interfaccia: build normale del fork (dist) + web/ipad-shim.js + ha-backup.json (solo restoreUrl)
#  2) progetto Xcode generato con XcodeGen (project.yml), firma automatica con il tuo team Apple Developer
#  3) installazione sull'iPad collegato (cavo o stessa rete) con devicectl, poi avvio
# Uso: cd ~/Documents/Smarthome/lg-webos/webos-iptv-player/ios && bash build_ipad.sh [--no-install | --ipa]
#      --ipa: IPA senza firma in ios/dist/ (la usa la CI; la firma la mette Sideloadly), senza ha-backup.json
# Variabili: TEAM_ID (altrimenti letto dal certificato "Apple Development"), IPAD (identificativo devicectl),
#            HA_BACKUP (default ../ha-backup.json, poi ../../ha-backup.json)
set -e
cd "$(dirname "$0")"
FORK=..
command -v xcodegen >/dev/null || { echo "Manca XcodeGen: brew install xcodegen"; exit 1; }
if ! xcodebuild -version >/dev/null 2>&1; then
  X=$(ls -d /Applications/Xcode*.app 2>/dev/null | head -1)
  if [ -n "$X" ]; then echo "Xcode c'e' ma non e' attivo: sudo xcode-select -s \"$X/Contents/Developer\" && sudo xcodebuild -license accept"
  else echo "Manca Xcode: installalo dall'App Store, aprilo una volta, poi rilancia"; fi
  exit 1
fi
xcodebuild -version | head -1
IPA=0; [ "$1" = "--ipa" ] && IPA=1

if [ $IPA = 1 ]; then TEAM_ID=""; else
TEAM_ID="${TEAM_ID:-$(security find-certificate -c "Apple Development" -p 2>/dev/null \
  | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
  | awk -F'= ' '/organizationalUnitName/{print $2; exit}')}"
[ -n "$TEAM_ID" ] || { echo "Team Apple non trovato: Xcode → Impostazioni → Account → aggiungi il tuo Apple ID (oppure TEAM_ID=XXXXXXXXXX bash build_ipad.sh)"; exit 1; }
fi
APP_VERSION=$(node -p "require('$FORK/package.json').version")
APP_BUILD=$(git -C "$FORK" rev-list --count HEAD)
export TEAM_ID APP_VERSION APP_BUILD
echo "== IPTV iPad $APP_VERSION ($APP_BUILD), team $TEAM_ID"

(cd "$FORK" && [ -d node_modules ] || npm ci --no-audit --no-fund --loglevel=error)
# --preview: aggiunge js/preview-libs.js (hls.js + mpegts.js). Senza, fuori da webOS live HLS e .ts
# finiscono in riproduzione diretta e falliscono; la Fire non ne ha bisogno (ExoPlayer nativo).
(cd "$FORK" && node esbuild.config.mjs --preview)
[ -f "$FORK/dist/js/preview-libs.js" ] || { echo "Manca dist/js/preview-libs.js"; exit 1; }
rm -rf www && cp -R "$FORK/dist" www
cp web/ipad-shim.js web/ipad-native.js www/js/
HB="${HA_BACKUP:-}"; [ $IPA = 1 ] && HB=/nessuno; [ -n "$HB" ] || { [ -f "$FORK/ha-backup.json" ] && HB="$FORK/ha-backup.json" || HB="$FORK/../ha-backup.json"; }
python3 - www "$HB" <<'P'
import sys, json
www, hb = sys.argv[1], sys.argv[2]
h = open(www + '/index.html').read()
meta = '<meta name="viewport" content="width=1920, height=1080, initial-scale=1.0">'
assert meta in h, 'viewport di index.html cambiato: aggiornare build_ipad.sh'
h = h.replace(meta, meta + '\n  <script src="js/ipad-shim.js"></script>\n  <script src="js/ipad-native.js"></script>', 1)
h = h.replace('<title>webOS IPTV Player</title>', '<title>IPTV</title>')
open(www + '/index.html', 'w').write(h)
try:
    j = json.load(open(hb))
    # l'iPad legge il backup della LG ma non lo sovrascrive mai (niente webhook)
    json.dump({'restoreUrl': j.get('restoreUrl', ''), 'webhookUrl': ''}, open(www + '/ha-backup.json', 'w'))
    print('ripristino configurazione da', 'HA' if j.get('restoreUrl') else 'nessuno')
except Exception as e:
    print('ha-backup.json non trovato: niente ripristino automatico', e)
P

xcodegen generate --quiet
command -v pod >/dev/null || { echo "Manca CocoaPods (serve per VLCKit): brew install cocoapods"; exit 1; }
pod install --silent
if [ $IPA = 1 ]; then
  xcodebuild -workspace IPTVPad.xcworkspace -scheme IPTVPad -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build -quiet
  rm -rf dist/Payload && mkdir -p dist/Payload
  cp -R build/Build/Products/Release-iphoneos/IPTVPad.app dist/Payload/
  (cd dist && rm -f "IPTVPad-$APP_VERSION.ipa" && zip -qry "IPTVPad-$APP_VERSION.ipa" Payload && rm -rf Payload)
  echo "== IPA: $(pwd)/dist/IPTVPad-$APP_VERSION.ipa"
  exit 0
fi
xcodebuild -workspace IPTVPad.xcworkspace -scheme IPTVPad -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$TEAM_ID" build -quiet
APP=build/Build/Products/Release-iphoneos/IPTVPad.app
echo "== App: $(pwd)/$APP"
[ "$1" = "--no-install" ] && exit 0

if [ -z "$IPAD" ]; then
  J=$(mktemp)
  xcrun devicectl list devices --json-output "$J" >/dev/null
  IPAD=$(python3 - "$J" <<'P'
import sys, json
devs = json.load(open(sys.argv[1])).get('result', {}).get('devices', [])
ipads = [d for d in devs if d.get('hardwareProperties', {}).get('deviceType') == 'iPad'
         and d.get('connectionProperties', {}).get('pairingState') == 'paired']
ipads.sort(key=lambda d: d.get('connectionProperties', {}).get('tunnelState') != 'connected')
print(ipads[0]['identifier'] if ipads else '')
P
)
  rm -f "$J"
fi
[ -n "$IPAD" ] || { echo "Nessun iPad abbinato: collegalo col cavo, sblocca e autorizza il Mac (e attiva Modalità sviluppatore sull'iPad)"; exit 1; }
echo "== Installazione su iPad $IPAD"
xcrun devicectl device install app --device "$IPAD" "$APP"
xcrun devicectl device process launch --device "$IPAD" org.frengineering.iptvpad >/dev/null && echo "== Avviata"
echo "$(date '+%Y-%m-%d %H:%M') ipad $IPAD djrazvan88/webos-iptv-player $APP_VERSION ($APP_BUILD) installato via devicectl" >> "$FORK/../log_lg.txt"
