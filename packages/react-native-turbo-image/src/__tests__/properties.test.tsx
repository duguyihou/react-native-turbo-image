// Property tests for the JS layer: each states an invariant that a bug fixed
// in the past broke, and checks it against many generated props and event
// orders. The native view and module are mocked, as in TurboImage.test.tsx,
// so these assert what native *receives*. docs/bug-properties.md lists every
// fixed bug and the test that now holds its invariant.
//
// A failure names its seed; rerun that one case with
// TURBOIMAGE_PROPERTY_SEED=<seed>, or scale up with
// TURBOIMAGE_PROPERTY_CASES=<n> (default 200 per property).
//
// No fast-check: the generators below are a few lines, and the package takes
// no test dependency for them.

import { afterEach, beforeEach, describe, expect, it, jest } from '@jest/globals';
import { act } from 'react';
import type { ComponentType } from 'react';
import { ActivityIndicator, StyleSheet } from 'react-native';
import { create } from 'react-test-renderer';
import type { ReactTestRenderer } from 'react-test-renderer';

import { TurboImage } from '../index';
import type { TurboImageProps } from '../index';

const mockNativeView = { mounts: 0 };
jest.mock('../TurboImageViewNativeComponent', () => {
  const { createElement, useEffect } = require('react') as typeof import('react');
  return {
    __esModule: true,
    default: function MockTurboImageView(props: Record<string, unknown>) {
      useEffect(() => {
        mockNativeView.mounts += 1;
      }, []);
      return createElement('TurboImageView', props);
    },
  };
});

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

// --- harness -------------------------------------------------------------------

// mulberry32: small, seedable, and the same on every JS engine.
class Gen {
  private state: number;
  constructor(seed: number) {
    this.state = seed >>> 0;
  }
  unit(): number {
    this.state = (this.state + 0x6d2b79f5) >>> 0;
    let t = this.state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  }
  integer(lo: number, hi: number): number {
    return lo + Math.floor(this.unit() * (hi - lo + 1));
  }
  chance(percent: number): boolean {
    return this.unit() * 100 < percent;
  }
  pick<T>(items: readonly T[]): T {
    return items[this.integer(0, items.length - 1)] as T;
  }
  text(alphabet: string, maxLength: number): string {
    let out = '';
    for (let i = this.integer(0, maxLength); i > 0; --i) {
      out += alphabet[this.integer(0, alphabet.length - 1)];
    }
    return out;
  }
}

const CASES = Number(process.env.TURBOIMAGE_PROPERTY_CASES) || 200;

function forAll(property: (gen: Gen) => void, cases = CASES) {
  const only = process.env.TURBOIMAGE_PROPERTY_SEED;
  const seeds = only ? [Number(only)] : Array.from({ length: cases }, (_, i) => i * 2654435761 + 1);
  for (const seed of seeds) {
    try {
      property(new Gen(seed));
    } catch (error) {
      (error as Error).message = `seed ${seed >>> 0}: ${(error as Error).message}`;
      throw error;
    }
  }
}

const NativeView = 'TurboImageView' as unknown as ComponentType<Record<string, unknown>>;
const AVATAR = { uri: 'https://cdn.example.com/avatars/ada.jpg' };

function render(props: Partial<TurboImageProps> = {}): ReactTestRenderer {
  let renderer!: ReactTestRenderer;
  act(() => {
    renderer = create(<TurboImage source={AVATAR} {...props} />);
  });
  return renderer;
}
const nativeProps = (renderer: ReactTestRenderer) => renderer.root.findByType(NativeView).props;
const unmount = (renderer: ReactTestRenderer) => act(() => renderer.unmount());

beforeEach(() => {
  mockNativeView.mounts = 0;
  jest.useFakeTimers();
  // The properties feed props that warn in development by design.
  jest.spyOn(console, 'warn').mockImplementation(() => {});
});

afterEach(() => {
  jest.restoreAllMocks();
  jest.useRealTimers();
});

// --- enum props ----------------------------------------------------------------

// #312, #347 (c29ec9e): 1.x forwarded whatever `resizeMode` it was given. An
// unset one left Android without a mode, and a value native did not know
// crashed the view manager ("Error while updating property 'resizeMode'").
// Codegen's parser aborts on an unknown string too, so only the spec's own
// values, or nothing, ever reach native.
describe('enum props', () => {
  const RESIZE_MODES = ['contain', 'cover', 'stretch', 'center', 'scale-down'];
  const CACHE_POLICIES = ['default', 'memoryOnly', 'noCache', 'cacheOnly', 'urlCache'];
  // Other libraries' names, near misses, and keys every object inherits.
  const STRAYS = [
    '',
    'Cover',
    'COVER',
    'cover ',
    'fill',
    'none',
    'repeat',
    'scaleDown',
    'memory-disk',
    'disk',
    'memory',
    'toString',
    'constructor',
    '__proto__',
    'hasOwnProperty',
    'valueOf',
  ];

  it('send native a value of the spec, or nothing', () => {
    forAll((gen) => {
      const arbitrary = (known: string[]) =>
        gen.pick<() => unknown>([
          () => gen.pick(known),
          () => gen.pick(STRAYS),
          () => gen.text('covernt-D_ ', 10),
          () => undefined,
          () => null,
        ])();
      const resizeMode = arbitrary(RESIZE_MODES);
      const cachePolicy = arbitrary(CACHE_POLICIES);
      const renderer = render({ resizeMode, cachePolicy } as Partial<TurboImageProps>);
      const sent = nativeProps(renderer);

      // A value of the spec passes through; anything else is dropped.
      expect(sent.resizeMode).toBe(
        RESIZE_MODES.includes(resizeMode as string) ? resizeMode : undefined
      );
      expect(sent.cachePolicy).toBe(
        CACHE_POLICIES.includes(cachePolicy as string) ? cachePolicy : undefined
      );
      unmount(renderer);
    });
  });
});

// --- source --------------------------------------------------------------------

describe('source', () => {
  // #318: a `source` the app had not finished building crashed the Android
  // view manager ("Error while updating property 'source'"). Whatever the
  // app passes, native gets an object with a string `uri` (empty when there
  // is nothing to load, which the core reports as `invalidRequest`), and
  // rendering never throws.
  it('always reaches native as an object with a string uri', () => {
    forAll((gen) => {
      const source = gen.pick<() => unknown>([
        () => undefined,
        () => null,
        () => gen.integer(-3, 4000), // an asset id, known or not
        () => ({ uri: gen.text('htps:/.acdn?=&#% ', 30) }),
        () => ({ uri: 'https://cdn.example.com/a.jpg', cacheKey: gen.text('abc:/', 6) }),
        () => ({ uri: '', headers: {} }),
        () => ({ uri: 'file:///photos/a.jpg', headers: undefined }),
      ])();
      const renderer = render({ source } as Partial<TurboImageProps>);
      const sent = nativeProps(renderer).source as { uri?: unknown };
      expect(typeof sent).toBe('object');
      // A source that names a URI keeps it; anything else resolves to a
      // string of React Native's choosing, or to the empty one.
      const named =
        source != null && typeof source === 'object' ? (source as { uri: string }).uri : sent.uri;
      expect(typeof sent.uri).toBe('string');
      expect(sent.uri).toBe(named);
      unmount(renderer);
    });
  });

  // #356 (1f4c356): Android read `source.headers` with a cast that never
  // matched what JS sent, so no header left the device. Every shape the type
  // accepts (a record, pairs, a fetch `Headers`) reaches native as the same
  // list of { name, value } strings, in order.
  it('sends the same headers whichever shape they were given in', () => {
    forAll((gen) => {
      const names = ['Authorization', 'X-Token', 'accept', 'If-None-Match', 'x_y.z~'];
      const pairs: [string, string][] = [];
      for (const name of names) {
        if (gen.chance(50)) {
          pairs.push([name, gen.text('abc XYZ09-_=;/', 12)]);
        }
      }
      const expected = pairs.map(([name, value]) => ({ name, value }));
      const shapes = {
        record: Object.fromEntries(pairs),
        pairs,
        headersLike: {
          forEach(callback: (value: string, name: string) => void) {
            for (const [name, value] of pairs) callback(value, name);
          },
        },
      };
      for (const headers of Object.values(shapes)) {
        const renderer = render({ source: { ...AVATAR, headers } });
        expect((nativeProps(renderer).source as { headers: unknown }).headers).toEqual(expected);
        unmount(renderer);
      }
    });
  });
});

// --- placeholder ---------------------------------------------------------------

// #360 (5ab1430): the check for "one placeholder at a time" counted keys, so
// it passed objects it should not have and the native side picked a kind by
// its own precedence. Exactly the placeholders that name more than one kind
// are rejected (in development), however the kinds are spelled.
describe('placeholder', () => {
  it('is rejected exactly when it names more than one kind', () => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    forAll((gen) => {
      const placeholder: Record<string, string | undefined> = {};
      let kinds = 0;
      for (const kind of ['blurhash', 'thumbhash', 'memoryCacheKey', 'uri']) {
        const value = gen.pick<() => string | undefined | null>([
          () => 'LEHV6nWB2yk8pyo0adR*.7kCMdnj',
          () => undefined,
          () => '',
          () => null,
        ])();
        if (gen.chance(60)) {
          placeholder[kind] = value as string | undefined;
          kinds += value ? 1 : 0;
        }
      }
      let thrown = '';
      try {
        unmount(render({ placeholder } as Partial<TurboImageProps>));
      } catch (error) {
        thrown = (error as Error).message;
      }
      expect(thrown.includes('choose only one placeholder')).toBe(kinds > 1);
      expect(thrown === '').toBe(kinds <= 1);
    });
  });
});

// --- layout --------------------------------------------------------------------

// #284 (ed981db): `style` went to the inner native view while a wrapper got
// only the radius, so `borderWidth` and `borderColor` drew nothing on
// Android. Whatever else is set, the app's style lands whole on the
// outermost view (the one a ref measures), and the image fills it.
describe('layout', () => {
  it("puts the app's style on the outermost view, whatever else is set", () => {
    forAll((gen) => {
      const style: Record<string, unknown> = { width: gen.integer(1, 400) };
      if (gen.chance(60)) style.borderWidth = gen.integer(0, 8);
      if (gen.chance(60)) style.borderColor = gen.pick(['#000', '#e63946', 'transparent']);
      if (gen.chance(60)) style.borderRadius = gen.integer(0, 40);
      if (gen.chance(30)) style.backgroundColor = '#1d3557';
      if (gen.chance(20)) style.overflow = 'visible';
      const props: Partial<TurboImageProps> = {
        style,
        rounded: gen.chance(30),
        indicator: gen.pick([undefined, {}, { style: 'large' as const }]),
        placeholder: gen.chance(30) ? { blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' } : undefined,
      };
      const renderer = render(props);
      const outermost = renderer.toJSON() as unknown as {
        type: string;
        props: { style: unknown };
      };
      const flat = StyleSheet.flatten(outermost.props.style as object) as Record<string, unknown>;
      for (const [key, value] of Object.entries(style)) {
        // `rounded` is the one prop that overrides the style: it sets the
        // radius and clips to it.
        if (props.rounded && (key === 'borderRadius' || key === 'overflow')) continue;
        expect([key, flat[key]]).toEqual([key, value]);
      }
      // With a container, the image fills it and carries no style of its
      // own; without one, the image is the outermost view checked above.
      const hasContainer = outermost.type !== 'TurboImageView';
      expect(StyleSheet.flatten(nativeProps(renderer).style as object)).toEqual(
        hasContainer ? StyleSheet.flatten(StyleSheet.absoluteFill) : flat
      );
      unmount(renderer);
    });
  });
});

// --- indicator -----------------------------------------------------------------

// #236 (ccac91a): JS always sent native an `indicator` object, so a spinner
// showed over every image, asked for or not. The spinner is on screen
// exactly while an `indicator` is set, no placeholder stands in for it, and
// a load has been running for 150 ms; the native view never remounts for it
// (a remount restarts the load); and the app's own handlers hear every event
// once.
describe('indicator', () => {
  it('spins exactly while a load it was asked to show has run for 150 ms', () => {
    forAll((gen) => {
      const indicator = gen.pick([undefined, {}, { style: 'medium' as const, color: '#e63946' }]);
      const wanted = indicator != null && Object.keys(indicator).length > 0;
      const onStart = jest.fn<NonNullable<TurboImageProps['onStart']>>();
      const onCompletion = jest.fn<NonNullable<TurboImageProps['onCompletion']>>();
      let placeholder = gen.chance(30) ? { blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' } : undefined;
      const element = () => (
        <TurboImage
          source={AVATAR}
          indicator={indicator}
          placeholder={placeholder}
          onStart={onStart}
          onCompletion={onCompletion}
        />
      );
      let renderer!: ReactTestRenderer;
      act(() => {
        renderer = create(element());
      });

      const fire = (name: 'onStart' | 'onCompletion') =>
        act(() => (nativeProps(renderer)[name] as (event: unknown) => void)({ nativeEvent: {} }));

      // The model: when the running load started, if one is running.
      let now = 0;
      let startedAt: number | undefined;
      let starts = 0;
      let completions = 0;
      const steps = gen.integer(1, 25);
      for (let i = 0; i < steps; ++i) {
        switch (gen.integer(0, 3)) {
          case 0:
            // A new load supersedes one in flight: native closes the old one
            // first (every onStart gets one onCompletion), then starts.
            if (startedAt !== undefined) {
              fire('onCompletion');
              completions += 1;
            }
            fire('onStart');
            startedAt = now;
            starts += 1;
            break;
          case 1:
            if (startedAt === undefined) break;
            fire('onCompletion');
            startedAt = undefined;
            completions += 1;
            break;
          case 2: {
            const ms = gen.pick([1, 49, 100, 149, 150, 151, 400]);
            act(() => jest.advanceTimersByTime(ms));
            now += ms;
            break;
          }
          default:
            placeholder = placeholder ? undefined : { blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' };
            act(() => renderer.update(element()));
            break;
        }
        const spinning = startedAt !== undefined && now - startedAt >= 150;
        const expected = wanted && placeholder === undefined && spinning ? 1 : 0;
        expect(renderer.root.findAllByType(ActivityIndicator).length).toBe(expected);
        expect(mockNativeView.mounts).toBe(1);
        expect(onStart).toHaveBeenCalledTimes(starts);
        expect(onCompletion).toHaveBeenCalledTimes(completions);
      }
      unmount(renderer);
      // Nothing left to fire on an unmounted view.
      expect(jest.getTimerCount()).toBe(0);
      mockNativeView.mounts = 0;
    });
  });
});
