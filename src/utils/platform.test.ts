// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest';
import { isFireTvNative, isWebOS, isWebOS26OrLater, isWebOS4, isWebOSBefore6, webOSRelease } from './platform';

const w = window as unknown as { FireNative?: unknown };
const original = Object.getOwnPropertyDescriptor(navigator, 'userAgent');

function setChromium(version: number | null, webOS = true): void {
  const engine = version === null ? '' : ` Chrome/${String(version)}.0.0.0`;
  Object.defineProperty(navigator, 'userAgent', {
    configurable: true,
    value: `Mozilla/5.0 (${webOS ? 'Web0S; ' : ''}Linux)${engine} Safari/537.36`,
  });
}

afterEach(() => {
  delete w.FireNative;
  if (original) Object.defineProperty(navigator, 'userAgent', original);
  else delete (navigator as unknown as { userAgent?: string }).userAgent;
});

describe('platform', () => {
  it('treats the Fire TV shell as the native (webOS) playback path', () => {
    expect(isFireTvNative()).toBe(false);
    w.FireNative = {};
    expect(isFireTvNative()).toBe(true);
    expect(isWebOS()).toBe(true);
  });

  it('gives the Fire TV shell no webOS release, whatever its WebView engine', () => {
    setChromium(140, false);
    w.FireNative = {};
    expect(webOSRelease()).toBe(0);
    expect([isWebOS4(), isWebOSBefore6(), isWebOS26OrLater()]).toEqual([false, false, false]);
  });
});

describe('webOSRelease', () => {
  it.each([
    [53, 4], [67, 4], [68, 5], [79, 6], [87, 22], [120, 25], [131, 25], [132, 26], [150, 26], [38, 4],
  ])('maps Chromium %i to webOS %i', (chromium, release) => {
    setChromium(chromium);
    expect(webOSRelease()).toBe(release);
  });

  it('is 0 off webOS or without a Chromium version', () => {
    setChromium(132, false);
    expect(webOSRelease()).toBe(0);
    setChromium(null);
    expect(webOSRelease()).toBe(0);
  });

  it('keeps the release checks on their boundaries', () => {
    setChromium(68);
    expect([isWebOS4(), isWebOSBefore6(), isWebOS26OrLater()]).toEqual([false, true, false]);
    setChromium(79);
    expect(isWebOSBefore6()).toBe(false);
    setChromium(132);
    expect(isWebOS26OrLater()).toBe(true);
  });
});
