// A view module for the pstack /statechart skill: the words it puts on the
// states and arrows of ViewLifecycle.tla. Give it to /statechart as the view.
// It only reads the model's one variable, `s`; see Init in the .tla for the
// fields.

type Screen = { kind: 'blank' | 'placeholder' | 'image'; of: string };
type S = {
  mounted: boolean;
  uri: string;
  rkey: string;
  hash: string;
  spof: boolean;
  showing: 'none' | 'previous' | 'loaded' | 'failed';
  token: number;
  upToken: number;
  retryable: boolean;
  started: boolean;
  handle: number;
  screen: Screen;
  open: number;
};
type Vars = { s: S };

export const title = 'TurboImage view: what is on screen while loads come and go';

const waiting = (s: S) => s.token !== 0 || s.handle !== 0;

function screen(s: S): string {
  switch (s.screen.kind) {
    case 'blank':
      return 'Empty';
    case 'placeholder':
      return s.screen.of === s.hash ? 'Placeholder' : 'Placeholder the props no longer name';
    case 'image':
      if (s.showing === 'loaded' && s.screen.of === s.uri) return 'Loaded image';
      if (s.showing === 'previous') return 'Previous image, kept during the reload';
      return 'Image of another source';
  }
}

function load(s: S): string {
  if (!s.mounted) return 'View dropped';
  // An upgrade is a silent reload at a larger size: JS sees no events for it.
  if (s.upToken !== 0) return 'Sharpening, silently';
  if (waiting(s)) return s.open === 1 ? 'Loading' : 'Waiting, but JS saw the load end';
  if (s.open !== 0) return 'Idle, but JS still waits for onCompletion';
  if (s.showing === 'failed') return s.retryable ? 'Load failed, will retry' : 'Load failed';
  return 'Idle';
}

export const state = ({ s }: Vars) => ({ Screen: screen(s), Load: load(s) });

export function step(action: string, from: Vars, to: Vars): string {
  const a = from.s;
  const b = to.s;
  switch (action) {
    case 'Transaction': {
      if (!a.started)
        return b.uri === 'none' ? 'the view mounts with no usable source' : 'the view mounts';
      if (a.uri !== b.uri) {
        const what = b.uri === 'none' ? 'the source is cleared or invalid' : 'the source changes';
        return a.rkey !== b.rkey ? `${what}, with a new recyclingKey` : what;
      }
      if (a.hash !== b.hash) {
        return b.hash === 'none'
          ? 'the placeholder prop is removed'
          : 'the placeholder prop changes';
      }
      if (a.spof !== b.spof) return 'showPlaceholderOnFailure changes';
      return 'only recyclingKey changes';
    }
    case 'LoadSucceeds':
      if (a.upToken !== 0 && b.upToken === 0) return 'the sharper copy arrives';
      return b.showing === 'loaded' && a.showing !== 'loaded'
        ? 'the load succeeds'
        : 'a replaced load succeeds late';
    case 'LoadFails':
      // The upgrade's failure keeps the image; only the views' retry rule
      // (a network failure of a remote source) tells the two failures apart.
      if (a.upToken !== 0 && b.upToken === 0) return 'the sharper copy fails, the image stays';
      if (b.showing === 'failed' && a.showing !== 'failed') {
        return b.retryable
          ? 'the network fails a remote source'
          : 'the load fails for good (a server error, a bad image, a missing local file)';
      }
      return 'a replaced load fails late';
    case 'PlaceholderDecoded':
      // A failed decode or load paints nothing over the older placeholder.
      return a.screen.kind !== 'blank' && b.screen.kind === 'blank'
        ? 'a placeholder fails, and the old one is cleared'
        : 'a placeholder finishes decoding';
    case 'ViewDropped':
      return 'RN drops the view for good';
    case 'ViewRecycled':
      return 'the view is recycled for another component';
    case 'ViewGrows':
      return 'the view grows past its image';
    case 'Retry':
      return 'the app returns to the foreground';
    default:
      return action;
  }
}
