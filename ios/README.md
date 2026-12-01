# IPTV Player per iPad — creato da Filip Razvan

Guscio iPadOS per questa stessa app, come `firetv/` per la Fire TV: l'interfaccia è la build normale del fork,
quindi un solo sorgente e versioni allineate con LG e Fire.

- `IPTVPad/LocalServer.swift` — server su `http://localhost:47615` (solo dal dispositivo): serve `www/` e fa da
  proxy verso il provider su `/__p/<http|https>/<host>/<percorso>` (niente CORS né blocchi HTTP, playlist HLS
  rese assolute dopo un redirect). I webhook di Home Assistant sono bloccati: l'iPad legge il backup della LG
  ma non lo sovrascrive.
- `IPTVPad/WebViewController.swift` — WKWebView a tutto schermo, video in linea, AirPlay e Picture in Picture,
  ispezionabile da Safari sul Mac (Sviluppo → iPad).
- `web/ipad-shim.js` — scala 1920×1080 sulla larghezza dell'iPad; fascia comandi nello spazio libero in basso
  (frecce, OK, Indietro, CH+/CH−, tasti colore, ripetizione tenendo premuto); trascinamento sulla barra di
  avanzamento; SHA-256 per il PIN se manca `crypto.subtle`.
- `IPTVPad/NativePlayer.swift` + `web/ipad-native.js` — VLCKit (CocoaPods `MobileVLCKit`) per i file che il player
  di iOS non apre (MKV, AVI, WMV, FLV, MPEG, …): il `<video>` dell'app diventa virtuale e VLC disegna sotto la
  WKWebView trasparente, nello stesso rettangolo (stesso schema della Fire TV con ExoPlayer).
- Il resto si usa col dito: tocco su voci e pulsanti, scorrimento delle liste.

## Requisiti (una volta)
- Xcode con il tuo Apple ID in Impostazioni → Account (Apple Developer Program: firma valida un anno)
- `brew install xcodegen cocoapods` (solo per compilare sul Mac; di solito compila la CI GitHub)
- iPad collegato col cavo la prima volta: sblocca, "Autorizza questo computer", poi sull'iPad
  Impostazioni → Privacy e sicurezza → Modalità sviluppatore → attiva (riavvio). Dopo, anche in Wi-Fi.

## Build e installazione
```
cd ~/Documents/Smarthome/lg-webos/webos-iptv-player/ios && bash build_ipad.sh
```
`--no-install` compila soltanto; `TEAM_ID=…` e `IPAD=…` forzano team e dispositivo.

## Fuori casa
Il provider è su Internet: funziona ovunque. Il ripristino della configurazione da Home Assistant al primo
avvio richiede la rete di casa o la VPN (WireGuard/Tailscale).
