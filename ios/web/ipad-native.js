/* IPTV per iPad — player VLC nativo per i file che il player di iOS non apre (MKV, AVI, …).
 * Caricato dopo ipad-shim.js. Quando l'app imposta su un <video> un file con queste estensioni, quel
 * <video> diventa "virtuale": proprietà ed eventi di HTMLMediaElement vengono emulati con lo stato che
 * arriva da VLCKit (window.webkit.messageHandlers.vlc), e il suo rettangolo viene copiato sulla vista VLC
 * che sta sotto la WKWebView trasparente. Tutti gli altri <video> (MP4, HLS, live via MSE) restano
 * normali. Stesso schema di firetv/web/firetv-native.js (ExoPlayer).
 */
(function () {
  'use strict';
  var H = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vlc;
  if (!H) return;
  function send(o) { try { H.postMessage(o); } catch (e) { /* */ } }

  var NATIVE = /\.(mkv|avi|wmv|flv|mpe?g|vob|divx|xvid|3gp|rmvb|webm|ogv)$/i;
  function wantsNative(url) {
    try {
      var a = new URL(String(url), location.href);
      if (a.protocol !== 'http:' && a.protocol !== 'https:') return false;
      if (a.origin === location.origin) return false;   // già via proxy: decide l'app
      return NATIVE.test(a.pathname);
    } catch (e) { return false; }
  }

  var MP = HTMLMediaElement.prototype, VP = HTMLVideoElement.prototype;
  var states = new WeakMap();
  var active = null;
  var session = 0;
  var lastRect = '';

  function S(el) {
    var s = states.get(el);
    if (!s) {
      s = { on: false, url: '', paused: true, ct: 0, dur: NaN, ready: 0, net: 0, bufEnd: 0, vw: 0, vh: 0,
        err: null, ended: false, seeking: false, vol: 1, muted: false, rate: 1, live: false,
        loadedData: false, audio: null };
      states.set(el, s);
    }
    return s;
  }
  function on(el) { var s = states.get(el); return !!(s && s.on); }
  function fire(el, type) { try { el.dispatchEvent(new Event(type)); } catch (e) { /* */ } }
  function ranges(list) {
    return {
      length: list.length,
      start: function (i) { if (i >= list.length) throw new DOMException('IndexSizeError'); return list[i][0]; },
      end: function (i) { if (i >= list.length) throw new DOMException('IndexSizeError'); return list[i][1]; },
    };
  }

  // ---------------------------------------------------------------- AudioTrackList emulata
  function TrackList() { this._t = []; this._l = {}; this.length = 0; this.onchange = null; this.onaddtrack = null; this.onremovetrack = null; }
  TrackList.prototype.addEventListener = function (t, f) { (this._l[t] = this._l[t] || []).push(f); };
  TrackList.prototype.removeEventListener = function (t, f) { var a = this._l[t]; if (a) { var i = a.indexOf(f); if (i >= 0) a.splice(i, 1); } };
  TrackList.prototype._emit = function (t, track) {
    var e = { type: t, track: track || null, target: this };
    var h = this['on' + t]; if (typeof h === 'function') { try { h.call(this, e); } catch (x) { /* */ } }
    (this._l[t] || []).slice().forEach(function (f) { try { f.call(this, e); } catch (x) { /* */ } }, this);
  };
  TrackList.prototype.getTrackById = function (id) { for (var i = 0; i < this._t.length; i++) if (this._t[i].id === id) return this._t[i]; return null; };
  TrackList.prototype._set = function (arr) {
    var self = this, old = this._t.length, i;
    for (i = 0; i < Math.max(old, arr.length); i++) delete this[i];
    this._t = arr.map(function (a, idx) {
      var t = { id: String(idx), kind: idx === 0 ? 'main' : 'translation', label: a.label || '', language: a.lang || '', _enabled: !!a.sel };
      Object.defineProperty(t, 'enabled', {
        get: function () { return t._enabled; },
        set: function (v) {
          v = !!v; if (v === t._enabled) return;
          if (v) { self._t.forEach(function (o) { o._enabled = (o === t); }); send({ cmd: 'audio', index: idx }); self._emit('change'); }
          else t._enabled = false;
        },
      });
      return t;
    });
    this.length = this._t.length;
    for (i = 0; i < this._t.length; i++) this[i] = this._t[i];
    if (this._t.length !== old) this._t.forEach(function (t) { self._emit('addtrack', t); });
    else this._emit('change');
  };

  // ---------------------------------------------------------------- avvio / arresto
  function start(el, url) {
    var s = S(el);
    try { url = new URL(url, location.href).href; } catch (e) { /* */ }
    if (active && active !== el) stopNative(active);
    // il <video> vero resta senza sorgente: niente errori suoi
    origRemoveAttr.call(el, 'src');
    s.on = true; s.url = url;
    s.ct = 0; s.dur = NaN; s.ready = 0; s.bufEnd = 0; s.vw = 0; s.vh = 0; s.err = null; s.ended = false;
    s.seeking = false; s.live = false; s.loadedData = false; s.net = 2;
    s.paused = !(el.autoplay || el.hasAttribute('autoplay'));
    if (s.audio) s.audio._set([]);
    active = el;
    session++;
    document.documentElement.classList.add('ipad-native');
    send({ cmd: 'load', url: url, start: 0, autoplay: !s.paused, session: session });
    lastRect = ''; syncRect();
    fire(el, 'loadstart');
    if (!s.paused) fire(el, 'play');
  }

  function stopNative(el) {
    var s = states.get(el);
    if (!s || !s.on) return;
    s.on = false; s.url = ''; s.paused = true;
    if (active === el) {
      active = null; session++;
      send({ cmd: 'stop', session: session });
      document.documentElement.classList.remove('ipad-native');
      lastRect = '';
    }
    fire(el, 'emptied');
  }

  // ---------------------------------------------------------------- src / setAttribute / removeAttribute
  var srcDesc = Object.getOwnPropertyDescriptor(MP, 'src');   // già agganciata da ipad-shim (proxy)
  Object.defineProperty(MP, 'src', {
    configurable: true, enumerable: true,
    get: function () { return on(this) ? S(this).url : srcDesc.get.call(this); },
    set: function (v) {
      if (this instanceof HTMLVideoElement && wantsNative(v)) { start(this, String(v)); return; }
      stopNative(this);
      srcDesc.set.call(this, v);
    },
  });
  var origSetAttr = Element.prototype.setAttribute;
  Element.prototype.setAttribute = function (name, value) {
    if (this instanceof HTMLVideoElement && String(name).toLowerCase() === 'src') {
      if (wantsNative(value)) { start(this, String(value)); return; }
      stopNative(this);
    }
    return origSetAttr.call(this, name, value);
  };
  var origRemoveAttr = Element.prototype.removeAttribute;
  Element.prototype.removeAttribute = function (name) {
    if (this instanceof HTMLVideoElement && String(name).toLowerCase() === 'src') stopNative(this);
    return origRemoveAttr.call(this, name);
  };
  var origGetAttr = Element.prototype.getAttribute;
  Element.prototype.getAttribute = function (name) {
    if (this instanceof HTMLVideoElement && String(name).toLowerCase() === 'src' && on(this)) return S(this).url;
    return origGetAttr.call(this, name);
  };

  // ---------------------------------------------------------------- proprietà (virtuali solo se on)
  function wrap(proto, name, get, set) {
    var d = Object.getOwnPropertyDescriptor(proto, name);
    if (!d) return;
    Object.defineProperty(proto, name, {
      configurable: true, enumerable: d.enumerable,
      get: function () { return on(this) ? get.call(this, S(this)) : d.get.call(this); },
      set: d.set ? function (v) { if (on(this) && set) set.call(this, S(this), v); else d.set.call(this, v); } : undefined,
    });
  }
  wrap(MP, 'currentTime', function (s) { return s.ct; }, function (s, v) {
    v = Number(v) || 0; s.ct = v; s.seeking = true; s.ended = false; fire(this, 'seeking'); send({ cmd: 'seek', sec: v });
  });
  wrap(MP, 'duration', function (s) { return s.live ? Infinity : s.dur; });
  wrap(MP, 'paused', function (s) { return s.paused; });
  wrap(MP, 'ended', function (s) { return s.ended; });
  wrap(MP, 'seeking', function (s) { return s.seeking; });
  wrap(MP, 'readyState', function (s) { return s.ready; });
  wrap(MP, 'networkState', function (s) { return s.net; });
  wrap(MP, 'error', function (s) { return s.err; });
  wrap(MP, 'currentSrc', function (s) { return s.url; });
  wrap(MP, 'buffered', function (s) { return ranges(s.bufEnd > s.ct ? [[s.ct, s.bufEnd]] : []); });
  wrap(MP, 'seekable', function (s) { return ranges(!s.live && s.dur > 0 ? [[0, s.dur]] : []); });
  wrap(MP, 'volume', function (s) { return s.vol; }, function (s, v) {
    s.vol = Math.max(0, Math.min(1, Number(v))); send({ cmd: 'volume', v: s.muted ? 0 : s.vol }); fire(this, 'volumechange');
  });
  wrap(MP, 'muted', function (s) { return s.muted; }, function (s, v) {
    s.muted = !!v; send({ cmd: 'volume', v: s.muted ? 0 : s.vol }); fire(this, 'volumechange');
  });
  wrap(MP, 'playbackRate', function (s) { return s.rate; }, function (s, v) {
    s.rate = Number(v) || 1; send({ cmd: 'rate', r: s.rate }); fire(this, 'ratechange');
  });
  wrap(MP, 'audioTracks', function (s) { if (!s.audio) s.audio = new TrackList(); return s.audio; });
  wrap(VP, 'videoWidth', function (s) { return s.vw; });
  wrap(VP, 'videoHeight', function (s) { return s.vh; });

  var origLoad = MP.load, origPlay = MP.play, origPause = MP.pause;
  MP.load = function () { if (on(this)) { start(this, S(this).url); return; } return origLoad.call(this); };
  MP.play = function () {
    if (!on(this)) return origPlay.call(this);
    var s = S(this);
    if (s.paused) { s.paused = false; fire(this, 'play'); }
    if (s.ended) { s.ended = false; send({ cmd: 'seek', sec: 0 }); }
    send({ cmd: 'play' });
    if (s.ready >= 3) fire(this, 'playing');
    return Promise.resolve();
  };
  MP.pause = function () {
    if (!on(this)) return origPause.call(this);
    var s = S(this);
    if (!s.paused) { s.paused = true; fire(this, 'pause'); }
    send({ cmd: 'pause' });
  };

  // ---------------------------------------------------------------- eventi da VLC
  window.__ipadNative = {
    onEvent: function (e) {
      if (!active || e.session !== session) return;
      var el = active, s = S(el);
      switch (e.type) {
        case 'buffering':
          if (s.ready >= 3) { s.ready = 2; fire(el, 'waiting'); }
          break;
        case 'ready':
          if (s.ready < 1) { s.ready = 1; fire(el, 'durationchange'); fire(el, 'loadedmetadata'); }
          if (!s.loadedData) { s.loadedData = true; s.ready = 2; fire(el, 'loadeddata'); }
          if (s.ready < 4) { s.ready = 4; fire(el, 'canplay'); fire(el, 'canplaythrough'); }
          if (s.seeking) { s.seeking = false; fire(el, 'seeked'); fire(el, 'timeupdate'); }
          if (e.playing && !s.paused) fire(el, 'playing');
          break;
        case 'ended':
          if (!s.live) { s.ended = true; if (!s.paused) { s.paused = true; fire(el, 'pause'); } fire(el, 'ended'); }
          break;
        case 'pos':
          var live = !(e.dur > 0);
          if (live !== s.live) { s.live = live; fire(el, 'durationchange'); }
          if (!live && e.dur !== s.dur) { s.dur = e.dur; fire(el, 'durationchange'); }
          s.bufEnd = e.pos + 5;
          if (s.seeking && Math.abs(e.pos - s.ct) < 3) { s.seeking = false; fire(el, 'seeked'); }
          if (!s.seeking && e.pos !== s.ct) { s.ct = e.pos; fire(el, 'timeupdate'); }
          fire(el, 'progress');
          break;
        case 'size':
          if (e.w !== s.vw || e.h !== s.vh) {
            var first = !s.vw;
            s.vw = e.w; s.vh = e.h;
            if (first && s.ready >= 1) fire(el, 'loadedmetadata');
            fire(el, 'resize');
          }
          lastRect = ''; syncRect();
          break;
        case 'tracks':
          el.audioTracks._set(e.audio || []);
          break;
        case 'error':
          s.err = { code: 4, message: 'VLC: ' + (e.msg || 'errore'), MEDIA_ERR_ABORTED: 1, MEDIA_ERR_NETWORK: 2,
            MEDIA_ERR_DECODE: 3, MEDIA_ERR_SRC_NOT_SUPPORTED: 4 };
          s.net = 3;
          fire(el, 'error');
          break;
      }
    },
  };

  // ---------------------------------------------------------------- rettangolo del <video> → vista VLC
  function hidden(el) {
    if (!el.isConnected || el.getClientRects().length === 0) return true;
    var cs = getComputedStyle(el);
    return cs.visibility === 'hidden' || cs.display === 'none' || Number(cs.opacity) === 0;
  }
  function syncRect() {
    if (!active) return;
    if (!active.isConnected) { stopNative(active); return; }
    var r = active.getBoundingClientRect();
    var key = hidden(active) ? 'hidden' : [r.left, r.top, r.width, r.height, innerWidth].map(Math.round).join(',');
    if (key === lastRect) return;
    lastRect = key;
    if (key === 'hidden') send({ cmd: 'rect', x: 0, y: 0, w: 0, h: 0, vw: innerWidth });
    else send({ cmd: 'rect', x: r.left, y: r.top, w: r.width, h: r.height, vw: innerWidth });
  }
  setInterval(syncRect, 150);
  window.addEventListener('resize', function () { lastRect = ''; syncRect(); });

  // Con VLC attivo la pagina deve lasciar vedere la vista sotto
  var st = document.createElement('style');
  st.textContent = 'html.ipad-native,html.ipad-native body,html.ipad-native video{background:transparent!important}';
  (document.head || document.documentElement).appendChild(st);
})();
