import MobileVLCKit
import UIKit
import WebKit

/// Player VLC per i file che il player di iOS non apre (MKV, AVI, …).
/// JS → Swift: window.webkit.messageHandlers.vlc.postMessage({cmd, …})   (web/ipad-native.js)
/// Swift → JS: window.__ipadNative.onEvent({type, session, …})
/// La vista VLC sta sotto la WKWebView trasparente, nel rettangolo del <video> virtuale.
final class NativePlayer: NSObject, WKScriptMessageHandler, VLCMediaPlayerDelegate {
    weak var web: WKWebView?
    let videoView = UIView()
    private var player: VLCMediaPlayer?
    private var session = 0
    private var autoplay = true
    private var readySent = false
    private var lastPos = -1.0
    private var lastSize = CGSize.zero
    private var trackCount = -1
    private var audioIndexes: [Int32] = []

    override init() {
        super.init()
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = false
        videoView.isHidden = true
    }

    // MARK: - Comandi dalla pagina

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        let number = { (key: String) -> Double in (body[key] as? NSNumber)?.doubleValue ?? 0 }
        switch cmd {
        case "load":
            guard let text = body["url"] as? String, let url = URL(string: text) else { return }
            load(url, start: number("start"), autoplay: (body["autoplay"] as? Bool) ?? true,
                 session: Int(number("session")))
        case "play":
            player?.play()
        case "pause":
            player?.pause()
        case "seek":
            guard let p = player else { return }
            p.time = VLCTime(int: Int32(max(0, number("sec")) * 1000))
        case "stop":
            session = Int(number("session"))
            stop()
        case "volume":
            player?.audio?.volume = Int32(max(0, min(1, number("v"))) * 100)
        case "rate":
            player?.rate = Float(number("r") > 0 ? number("r") : 1)
        case "audio":
            let index = Int(number("index"))
            if index >= 0 && index < audioIndexes.count { player?.currentAudioTrackIndex = audioIndexes[index] }
        case "rect":
            setRect(x: number("x"), y: number("y"), w: number("w"), h: number("h"), viewportWidth: number("vw"))
        default:
            break
        }
    }

    private func load(_ url: URL, start: Double, autoplay: Bool, session: Int) {
        stop()
        self.session = session
        self.autoplay = autoplay
        readySent = false
        lastPos = -1
        lastSize = .zero
        trackCount = -1
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=3000")
        media.addOption(":http-reconnect")
        if start > 0 { media.addOption(":start-time=\(start)") }
        let p = VLCMediaPlayer()
        p.delegate = self
        p.drawable = videoView
        p.media = media
        player = p
        videoView.isHidden = false
        p.play()
    }

    private func stop() {
        guard let p = player else {
            videoView.isHidden = true
            return
        }
        p.delegate = nil
        p.stop()
        player = nil
        videoView.isHidden = true
    }

    private func setRect(x: Double, y: Double, w: Double, h: Double, viewportWidth: Double) {
        guard let web = web, viewportWidth > 0 else { return }
        let k = Double(web.bounds.width) / viewportWidth
        videoView.frame = CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
    }

    // MARK: - Eventi verso la pagina

    private func emit(_ type: String, _ fields: [String: Any] = [:]) {
        var event = fields
        event["type"] = type
        event["session"] = session
        guard let web = web, let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.__ipadNative&&window.__ipadNative.onEvent(\(json))", completionHandler: nil)
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        guard let p = player else { return }
        switch p.state {
        case .opening, .buffering:
            if p.isPlaying { ready(p) } else { emit("buffering") }
        case .playing, .esAdded:
            ready(p)
        case .paused:
            break
        case .ended:
            emit("ended")
        case .error:
            emit("error", ["msg": "riproduzione non riuscita"])
        case .stopped:
            break
        @unknown default:
            break
        }
    }

    private func ready(_ p: VLCMediaPlayer) {
        if !readySent || p.isPlaying {
            readySent = true
            emit("ready", ["playing": p.isPlaying])
            if !autoplay && p.isPlaying {
                autoplay = true
                p.pause()
            }
        }
        sendSizeAndTracks(p)
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard let p = player else { return }
        let pos = Double(p.time.intValue) / 1000
        if abs(pos - lastPos) < 0.25 { return }
        lastPos = pos
        let length = Double(p.media?.length.intValue ?? 0) / 1000
        emit("pos", ["pos": pos, "dur": length])
        sendSizeAndTracks(p)
    }

    private func sendSizeAndTracks(_ p: VLCMediaPlayer) {
        let size = p.videoSize
        if size.width > 0 && size != lastSize {
            lastSize = size
            emit("size", ["w": Int(size.width), "h": Int(size.height)])
        }
        let names = (p.audioTrackNames as? [String]) ?? []
        let indexes = ((p.audioTrackIndexes as? [NSNumber]) ?? []).map { $0.int32Value }
        if names.count != trackCount && names.count == indexes.count {
            trackCount = names.count
            var tracks: [[String: Any]] = []
            audioIndexes = []
            for (name, index) in zip(names, indexes) where index >= 0 {   // -1 = "Disabilita"
                audioIndexes.append(index)
                tracks.append(["label": name, "sel": index == p.currentAudioTrackIndex])
            }
            emit("tracks", ["audio": tracks])
        }
    }
}
