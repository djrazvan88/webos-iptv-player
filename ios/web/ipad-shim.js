/* IPTV per iPad — caricato prima dell'app (build_ipad.sh lo inserisce in index.html).
 * 1) scala l'interfaccia 1920×1080 sulla larghezza dell'iPad
 * 2) fetch/XHR verso altri host passano dal proxy dell'app (/__p/...): niente CORS né blocchi HTTP
 * 3) SHA-256 per il PIN se crypto.subtle manca
 * 4) fascia comandi in basso (sotto l'interfaccia 16:9): frecce, OK, Indietro, tasti colore,
 *    con ripetizione tenendo premuto, come il telecomando
 * 5) barra di avanzamento: si trascina col dito e al rilascio salta al punto
 */
(function () {
  'use strict';
  var O = location.origin;
  var W = Math.max(screen.width, screen.height);
  var H = Math.min(screen.width, screen.height);
  var SCALE = Math.min(W / 1920, H / 1080);

  var mv = document.querySelector('meta[name=viewport]');
  if (mv) mv.setAttribute('content', 'width=1920, initial-scale=' + SCALE + ', minimum-scale=' + SCALE +
    ', maximum-scale=' + SCALE + ', user-scalable=no, viewport-fit=cover');

  // --- proxy -----------------------------------------------------------------
  function px(u) {
    try {
      var a = new URL(u, location.href);
      if (a.origin === O) return u;
      if (a.protocol !== 'http:' && a.protocol !== 'https:') return u;
      return O + '/__p/' + a.protocol.slice(0, -1) + '/' + a.host + a.pathname + a.search;
    } catch (e) { return u; }
  }
  window.__ipadProxy = px;
  var xo = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function () {
    var args = Array.prototype.slice.call(arguments);
    args[1] = px(String(args[1]));
    return xo.apply(this, args);
  };
  var fo = window.fetch;
  window.fetch = function (input, init) {
    if (typeof input === 'string' || input instanceof URL) {
      input = px(String(input));
    } else if (input && input.url) {
      var n = px(input.url);
      if (n !== input.url) input = new Request(n, input);
    }
    return fo.call(this, input, init);
  };
  window.close = function () { /* su iPad si esce con il tasto Home */ };

  // <video src="http://provider/..."> diretto: iOS lo rifiuta (NotSupportedError, MEDIA_ERR 4), mentre lo
  // stesso file via proxy si apre (provato su un episodio MP4 H.264). Film, episodi e HLS nativo passano
  // quindi dal proxy; il getter restituisce l'URL originale, così l'app vede quello che ha impostato.
  var original = new WeakMap();
  function mediaSrc(el, v) {
    var p = px(String(v));
    if (p !== String(v)) original.set(el, { url: String(v), px: p }); else original.delete(el);
    return p;
  }
  function hookSrc(proto) {
    var d = Object.getOwnPropertyDescriptor(proto, 'src');
    if (!d || !d.set) return;
    Object.defineProperty(proto, 'src', {
      configurable: true, enumerable: d.enumerable,
      get: function () {
        var cur = d.get.call(this), o = original.get(this);
        return o && o.px === cur ? o.url : cur;
      },
      set: function (v) { d.set.call(this, mediaSrc(this, v)); },
    });
  }
  hookSrc(HTMLMediaElement.prototype);
  hookSrc(HTMLSourceElement.prototype);
  var setAttr = Element.prototype.setAttribute;
  Element.prototype.setAttribute = function (name, value) {
    if ((this instanceof HTMLMediaElement || this instanceof HTMLSourceElement) && String(name).toLowerCase() === 'src') {
      value = mediaSrc(this, value);
    }
    return setAttr.call(this, name, value);
  };

  // --- SHA-256 (solo se la pagina non ha crypto.subtle) --------------------------
  if (window.crypto && !window.crypto.subtle) {
    var K = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2];
    var sha256 = function (bytes) {
      var l = bytes.length, n = ((l + 9 + 63) >> 6) << 6, m = new Uint8Array(n), i, j;
      m.set(bytes); m[l] = 0x80;
      var dv = new DataView(m.buffer);
      dv.setUint32(n - 4, (l * 8) >>> 0); dv.setUint32(n - 8, Math.floor(l / 0x20000000));
      var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
      var w = new Array(64);
      for (i = 0; i < n; i += 64) {
        for (j = 0; j < 16; j++) w[j] = dv.getUint32(i + j * 4);
        for (j = 16; j < 64; j++) {
          var a = w[j - 15], b = w[j - 2];
          var s0 = ((a >>> 7) | (a << 25)) ^ ((a >>> 18) | (a << 14)) ^ (a >>> 3);
          var s1 = ((b >>> 17) | (b << 15)) ^ ((b >>> 19) | (b << 13)) ^ (b >>> 10);
          w[j] = (w[j - 16] + s0 + w[j - 7] + s1) | 0;
        }
        var A = h[0], B = h[1], C = h[2], D = h[3], E = h[4], F = h[5], G = h[6], Hh = h[7];
        for (j = 0; j < 64; j++) {
          var S1 = ((E >>> 6) | (E << 26)) ^ ((E >>> 11) | (E << 21)) ^ ((E >>> 25) | (E << 7));
          var t1 = (Hh + S1 + ((E & F) ^ (~E & G)) + K[j] + w[j]) | 0;
          var S0 = ((A >>> 2) | (A << 30)) ^ ((A >>> 13) | (A << 19)) ^ ((A >>> 22) | (A << 10));
          var t2 = (S0 + ((A & B) ^ (A & C) ^ (B & C))) | 0;
          Hh = G; G = F; F = E; E = (D + t1) | 0; D = C; C = B; B = A; A = (t1 + t2) | 0;
        }
        h[0] = (h[0] + A) | 0; h[1] = (h[1] + B) | 0; h[2] = (h[2] + C) | 0; h[3] = (h[3] + D) | 0;
        h[4] = (h[4] + E) | 0; h[5] = (h[5] + F) | 0; h[6] = (h[6] + G) | 0; h[7] = (h[7] + Hh) | 0;
      }
      var out = new DataView(new ArrayBuffer(32));
      for (i = 0; i < 8; i++) out.setUint32(i * 4, h[i] >>> 0);
      return out.buffer;
    };
    var toBytes = function (d) {
      if (d instanceof ArrayBuffer) return new Uint8Array(d);
      return new Uint8Array(d.buffer, d.byteOffset || 0, d.byteLength);
    };
    try {
      Object.defineProperty(window.crypto, 'subtle', { configurable: true, value: {
        digest: function (alg, data) {
          var name = typeof alg === 'string' ? alg : alg && alg.name;
          if (String(name).toUpperCase() !== 'SHA-256') return Promise.reject(new Error('solo SHA-256'));
          return Promise.resolve(sha256(toBytes(data)));
        },
      } });
    } catch (e) { /* */ }
  }

  // --- tasti del telecomando ---------------------------------------------------
  function key(code, name) {
    ['keydown', 'keyup'].forEach(function (type) {
      var ev = new KeyboardEvent(type, { key: name, bubbles: true, cancelable: true });
      Object.defineProperty(ev, 'keyCode', { get: function () { return code; } });
      Object.defineProperty(ev, 'which', { get: function () { return code; } });
      (document.activeElement || document.body || document).dispatchEvent(ev);
    });
  }

  var KEYS = [
    { id: 'back', label: '‹ Indietro', code: 27, name: 'Escape', cls: 'wide' },
    { gap: true },
    { id: 'left', label: '◀', code: 37, name: 'ArrowLeft', repeat: true },
    { id: 'up', label: '▲', code: 38, name: 'ArrowUp', repeat: true },
    { id: 'ok', label: 'OK', code: 13, name: 'Enter', cls: 'ok' },
    { id: 'down', label: '▼', code: 40, name: 'ArrowDown', repeat: true },
    { id: 'right', label: '▶', code: 39, name: 'ArrowRight', repeat: true },
    { gap: true },
    { id: 'chdown', label: 'CH−', code: 34, name: 'PageDown' },
    { id: 'chup', label: 'CH+', code: 33, name: 'PageUp' },
    { gap: true },
    { id: 'red', label: '', code: 403, name: 'ColorF0Red', cls: 'dot red' },
    { id: 'green', label: '', code: 404, name: 'ColorF1Green', cls: 'dot green' },
    { id: 'yellow', label: '', code: 405, name: 'ColorF2Yellow', cls: 'dot yellow' },
    { id: 'blue', label: '', code: 406, name: 'ColorF3Blue', cls: 'dot blue' },
  ];

  function buildBar() {
    var band = Math.round(H / SCALE - 1080);   // px CSS liberi sotto l'interfaccia
    var bar = document.createElement('div');
    bar.id = 'ipad-remote';
    var height = Math.max(96, Math.min(band - 16, 150));
    var css = document.createElement('style');
    css.textContent =
      'html,body{background:#000;-webkit-tap-highlight-color:transparent;-webkit-touch-callout:none}' +
      'body *:not(input):not(textarea){-webkit-user-select:none;user-select:none}' +
      '#ipad-remote{position:fixed;left:0;right:0;top:' + (1080 + Math.max(0, (band - height) / 2)) + 'px;height:' + height + 'px;' +
      'display:flex;align-items:center;justify-content:center;gap:18px;z-index:2147483646;' +
      'font:600 34px/1 -apple-system,system-ui,sans-serif;touch-action:none}' +
      '#ipad-remote button{height:' + height + 'px;min-width:' + height + 'px;padding:0 28px;border:0;border-radius:24px;' +
      'background:rgba(255,255,255,.12);color:#eee;font:inherit}' +
      '#ipad-remote button.pressed{background:rgba(255,255,255,.35)}' +
      '#ipad-remote button.wide{min-width:260px}' +
      '#ipad-remote button.ok{background:rgba(255,255,255,.22)}' +
      '#ipad-remote button.dot{min-width:0;width:' + Math.round(height * 0.62) + 'px;height:' + Math.round(height * 0.62) + 'px;padding:0;border-radius:50%}' +
      '#ipad-remote .red{background:#c62828}#ipad-remote .green{background:#2e7d32}' +
      '#ipad-remote .yellow{background:#f9a825}#ipad-remote .blue{background:#1565c0}' +
      '#ipad-remote .gap{width:40px}';
    document.head.appendChild(css);
    if (band < 60) return;   // niente spazio sotto (schermo 16:9): niente fascia
    KEYS.forEach(function (k) {
      if (k.gap) { var g = document.createElement('div'); g.className = 'gap'; bar.appendChild(g); return; }
      var b = document.createElement('button');
      b.type = 'button';
      b.textContent = k.label;
      if (k.cls) b.className = k.cls;
      var timer = null;
      var stop = function () {
        if (timer) { clearTimeout(timer); clearInterval(timer); timer = null; }
        b.classList.remove('pressed');
      };
      b.addEventListener('touchstart', function (e) {
        e.preventDefault();   // niente click/mouse simulati: per l'app è un tasto, non il puntatore
        b.classList.add('pressed');
        key(k.code, k.name);
        if (k.repeat) {
          timer = setTimeout(function () {
            timer = setInterval(function () { key(k.code, k.name); }, 110);
          }, 420);
        }
      }, { passive: false });
      b.addEventListener('touchend', stop);
      b.addEventListener('touchcancel', stop);
      bar.appendChild(b);
    });
    document.body.appendChild(bar);
  }

  // --- trascinamento sulla barra di avanzamento ----------------------------------
  function seekDrag() {
    var bar = null, x = 0, y = 0;
    function mouse(type, target) {
      target.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, view: window }));
    }
    document.addEventListener('touchstart', function (e) {
      var t = e.touches[0];
      var el = t && document.elementFromPoint(t.clientX, t.clientY);
      bar = el && el.closest ? el.closest('[data-seekbar]') : null;
      if (!bar) return;
      e.preventDefault();
      x = t.clientX; y = t.clientY;
      mouse('mousemove', bar);
    }, { passive: false, capture: true });
    document.addEventListener('touchmove', function (e) {
      if (!bar) return;
      e.preventDefault();
      x = e.touches[0].clientX;
      mouse('mousemove', bar);
    }, { passive: false, capture: true });
    document.addEventListener('touchend', function () {
      if (!bar) return;
      var b = bar; bar = null;
      mouse('click', b);
    }, true);
  }

  function ready() {
    buildBar();
    seekDrag();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', ready);
  else ready();
})();
