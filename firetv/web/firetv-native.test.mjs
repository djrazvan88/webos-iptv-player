// Regression test for firetv-native.js (1.21.3-fire): the media URL must never reach a real `src`
// attribute, or the WebView's own <video> plays the file in parallel to ExoPlayer (English AAC
// track heard over the selected AC3 one at the episode switch).
// Run: node firetv/web/firetv-native.test.mjs
import { readFileSync } from 'fs';
import { fileURLToPath } from 'url';
import assert from 'assert';
import { JSDOM } from 'jsdom';

const shim = readFileSync(fileURLToPath(new URL('./firetv-native.js', import.meta.url)), 'utf8');
const dom = new JSDOM('<!DOCTYPE html><body><video id="v"></video></body>', { runScripts: 'outside-only', url: 'http://app.local/' });
const w = dom.window;
const loads = [];
w.FireNative = {
  load: (url, type, start, autoplay) => loads.push({ url, type, autoplay }),
  stop() {}, play() {}, pause() {}, seek() {}, setVolume() {}, setRate() {}, setRect() {}, selectAudio() {},
};
w.setInterval = () => 0;
w.HTMLMediaElement.prototype.pause = function () {};
w.eval(shim);

// path used by playNative(): <source> child + load()
const v = w.document.getElementById('v');
v.removeAttribute('src');
v.innerHTML = '';
const so = w.document.createElement('source');
so.src = 'http://host/a.mkv';
so.type = 'video/x-matroska';
v.appendChild(so);
v.load();
assert.strictEqual(so.hasAttribute('src'), false, '<source> must not carry a real src');
assert.strictEqual(so.src, 'http://host/a.mkv');
assert.deepStrictEqual(loads.pop(), { url: 'http://host/a.mkv', type: 'video/x-matroska', autoplay: false });

// path used by recreateVideoEl() + `videoEl.src = url`
const fresh = w.document.createElement('video');
fresh.autoplay = true;
w.document.body.appendChild(fresh);
fresh.src = 'http://host/b.mkv';
assert.strictEqual(fresh.hasAttribute('src'), false, '<video> must not carry a real src');
assert.strictEqual(fresh.src, 'http://host/b.mkv');
assert.deepStrictEqual(loads.pop(), { url: 'http://host/b.mkv', type: '', autoplay: true });

// removeAttribute('src') clears the stored URL: load() then stops instead of replaying it
fresh.removeAttribute('src');
fresh.load();
assert.strictEqual(loads.length, 0);
console.log('firetv-native: ok');
