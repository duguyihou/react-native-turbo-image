# Verify the view lifecycle

The two native views run one small state machine, the C++ core's
`turboimage::ViewLifecycle`: props arrive, a load starts, a placeholder
decodes on another thread, the loader calls back, the view is reused. The
core decides and returns effects; each view carries them out. The bugs live in the orderings (a callback from a load that
was replaced, a placeholder that finishes decoding after the image arrived),
and the smoke suite only observes events, so it cannot see most of them.

`verification/view-lifecycle/ViewLifecycle.tla` is a TLA+ model of that state machine. TLC, a model
checker, tries **every order** of the steps within the bounds below and checks
the rules after each one.

## Run it

```sh
bash scripts/check-view-lifecycle.sh
```

From the repo root. About 4 minutes on an M-series Mac (2026-12-22: TLC generates 1.8 times the states it did on 2026-12-11, when it took 2). Needs `java` (11+) and, on the first run, the
network: it downloads TLC v1.7.4 into `tmp/tlc/` (gitignored) and checks
its SHA-256. Exit status 0 and two `ok` lines mean nothing changed:

```
ok       Android: all rules hold (...)
ok       Ios: all rules hold (...)
```

CI runs the same script in the `View lifecycle model (TLA+)` job of
`.github/workflows/v2-ci.yml`, on every pull request.

`check-view-lifecycle.sh Ios` runs one config. Each run's full TLC output, with the
counterexample when a rule breaks, is in `tmp/tlc/<config>.out`.

## The rules

Each is an invariant of that name in the model.

| Rule | What it says | Harm if it breaks |
| --- | --- | --- |
| `NoWrongImage` | An image on screen is the one the current source names, or the previous one kept on purpose while its replacement loads. | A list cell shows another row's picture. |
| `PreviousImageOnlyForSameKey` | The previous image is kept only across a reload that left `recyclingKey` alone, only while that load runs, and it is a loaded image, never a placeholder. | A recycled cell shows the old row's image until the new one arrives. |
| `LoadedImageStays` | Once a load has succeeded, its image stays: no placeholder and no other load's image replaces it. | The picture flips back to a blur after loading. |
| `FailedViewIsEmpty` | After a failed load without `showPlaceholderOnFailure`, the view shows nothing. | A placeholder or old image hides the failure. |
| `EventsBalanced` | JS has seen exactly one `onStart` without its `onCompletion` while the view waits for a load, and none otherwise. | The `indicator` spinner in `src/index.tsx` never stops, or app code counting loads goes wrong. |
| `WaitsOnlyForRunningLoad` | The load the view is waiting for can still call back. | The view waits forever for a load that already ended. |
| `NoStalePlaceholderPaint` | A placeholder decoded for props the view no longer has is never painted. | A flash of the previous row's blurhash. |
| `PlaceholderIsCurrent` | The placeholder on screen is the one the props name (or the old one while the new one decodes). | A placeholder the app removed stays up until the load ends. |
| `UpgradeOnlyOverLoadedImage` | An upgrade (a silent reload at a larger size) runs only over the current source's loaded image. | A sharper copy of the previous source lands over the new one, or over a placeholder. |
| `RetryOnlyAfterAFailure` | A failure is marked retryable only while the view shows it with nothing running. | A retry starts beside a load, over a loaded image, or for a source that has since changed. |
| `DroppedViewLoadsNothing` | Once RN drops the view (Android `onDropViewInstance`, iOS `invalidate`), no load or upgrade of it is still running. | A view nobody will see again keeps downloading. |

## What the model covers

All paths are under `packages/react-native-turbo-image/`.

| Code | Model operator |
| --- | --- |
| `cpp/src/ViewLifecycle.cpp`: `placeholderAllowed`, `applyPlaceholder`, `placeholderDecoded`, `fail` (and its `placeholderFollows`) | `Allowed`, `ApplyPlaceholder`, `PlaceholderDecoded`, `Fail` (and its `follows`) |
| same file: `reload` | `Reload` |
| same file: `showPlaceholderOnFailureChanged` (`applyPlaceholder` only over a failure) | the `spofOnly` branch of `Transaction` |
| same file: `loadSucceeded`, `loadFailed` (the token guard) | `LoadSucceeded`, `LoadFailed` |
| same file: `drop`, `recycle` | `Drop`, `Recycle` |
| same file: `startUpgrade`, `upgradeSucceeded`, `upgradeFailed`; reload/recycle/drop cancelling an upgrade | `ViewGrows`, the `upToken` branches of `LoadSucceeded`, `LoadFailed`, `Reload`, `Drop`, `Recycle` |
| same file: `retry`, the `retryable` field (set by `loadFailed` for `Network`, cleared by `reload`, `recycle`, `drop` and `retry`) | `Retry`, the `net` argument of `LoadFailed`, the `retryable` clears in `Reload`, `Drop`, `Recycle` |
| `TurboImageView.kt` `retryFailedLoad` (from `hostListener.onHostResume`, `networkListener` via `NetworkReturns`, and the end of `onError`); `TurboImageComponentView.mm` `retryFailedLoad` (from `appWillEnterForeground`, `networkDidReturn`, and the end of the load's failure block) | `Retry` (when the app comes back is left open: any moment; the after-failure call is one main-thread run with the failure in the code, a separate step in the model, which allows more orders, never fewer) |
| `TurboImageView.kt` `onSizeChanged`, `setPadding`, `remember`, `upgradeIfOutgrown`; `TurboImageComponentView.mm` `updateLayoutMetrics:`, `rememberImage:`, `upgradeIfOutgrown` | `ViewGrows` (whether `needsLargerDecode` says yes is left open: any size is possible) |
| `android/src/main/java/com/turboimage/TurboImageView.kt`: prop setters, `onTransactionEnd`, `reload` | `Transaction` |
| same file: `perform` (each effect), `startLoad` (including `if (lifecycle.isInFlight(token)) handle = thisHandle`) | the effects written into `Reload`, `LoadSucceeded`, `LoadFailed`, `PerformCancel` |
| same file: `decodePlaceholder`'s `mainHandler.post { ... }`, then `showPlaceholder` (a failed decode shows nothing) | `PlaceholderDecoded` (`ok` false for a failure) |
| same file: `loadPlaceholder` (an image placeholder, `placeholder.uri`): the adapter's `loadPlaceholder` callback, which a memory hit may run inside the call; an unusable URI calls `showPlaceholder` with nothing inside the call | `PlaceholderDecoded`, or the `"shown"` / `"failed"` branches of `ApplyPlaceholder` (`PhArrivals`, constant `SyncPlaceholder`) |
| `android/src/main/java/com/turboimage/TurboImageViewManager.kt`: `onAfterUpdateTransaction`, `onDropViewInstance` | `Transaction`, `ViewDropped` |
| `android/.../loader/CoilRequests.kt`: `KeepCurrentImageTarget` (Coil paints on success, nothing on error) | the android paint in `LoadSucceeded`, none in `LoadFailed` |
| `ios/Fabric/TurboImageComponentView.mm`: `updateProps:oldProps:`, `finalizeUpdates:`, `reloadIfRequestChanged`, `reload` | `Transaction` |
| same file: `traitCollectionDidChange:` (a light/dark switch rebuilds the request of a dynamic `tint` or `monochrome`, then applies the placeholder) | `Transaction` with only the request changed |
| same file: `perform:step:` (each effect), `startLoad:token:` (including `if (_lifecycle.isInFlight(token)) _task = task`) | the effects written into `Reload`, `LoadSucceeded`, `LoadFailed`, `PerformCancel` |
| same file: `decodePlaceholder:`'s hop back to the main queue, then `showPlaceholder:generation:` (a failed decode shows nothing) | `PlaceholderDecoded` (`ok` false for a failure) |
| same file: `loadPlaceholder:generation:` (an image placeholder through the seam; the seam allows its completion inside the call; an unusable URI shows nothing inside the call) | `PlaceholderDecoded`, or the `"shown"` / `"failed"` branches of `ApplyPlaceholder` |
| same file: `prepareForRecycle` and the `_recycled` flag | `ViewRecycled` |
| same file: `invalidate` (RN's call for a view it will not reuse, instead of `prepareForRecycle`) | `ViewDropped` |
| Seam contracts in `android/.../loader/ImageLoaderAdapter.kt` and `ios/LoaderAPI/include/TIImageLoading.h` (callback once, none after cancel; on Android a detach does not end a load) | `CanCallBack`, the `HonoursCancel` and `SyncComplete` constants |
| When the adapters call back: `CoilImageLoaderAdapter.kt` `load` (inside `enqueue` for a memory hit), `ios/Nuke/NukeImageLoader.swift` `loadImage` (inside the call for a memory hit, otherwise from a `Task { @MainActor }`) | `SyncComplete` in `Android.cfg` / `Ios.cfg` |

The core's own tests (`cpp/tests/ViewLifecycleTest.cpp`, run by `bun run
test:core` and in CI) walk every order of events to a fixed depth against the
real C++ and check five of the rules below. They and this model overlap on
purpose: the tests run the code itself but with a simulated view; the model
goes deeper and covers the two things the tests leave out, that Coil paints
the Android view itself and what a transaction is.

**Last confirmed to describe the code at commit `63d52ac`** (2026-12-22).
Every commit since `27fb3c4` that touches a covered file was read, and then
each operator was compared with the current code. `27fb3c4` is not on
`main`, because the v2 branch was squashed into `4c5493b`. So the read
covered the squash's diff after `27fb3c4`, then `4c5493b..63d52ac`. Three
changes reached the model:

- Both views now show nothing for a placeholder that fails, whether a
  decode, a load or an unusable `placeholder.uri` (inside the call).
  `PlaceholderDecoded` has `ok`, and `ApplyPlaceholder`'s inline arrival is
  `PhArrivals`.
- `fail` no longer applies the placeholder for an invalid reload, because
  the transaction applies it next (`placeholderFollows`, `c3c3768`). This is
  the `follows` argument of `Fail`.
- iOS `invalidate` now calls `drop()`, so `ViewDropped` runs on both
  platforms and `ViewRecycled` never follows it. The new rule
  `DroppedViewLoadsNothing` checks that drop cancels what runs.

The `showPlaceholderOnFailure` step and the remote-only retry were already
in the model. Android's detach handling (`627290c`) keeps one callback per
load, so the model is unchanged for it. iOS's `traitCollectionDidChange:`
reload is a `Transaction` with only the request changed. Android 6,272,576
states, Ios 7,010,124. The model before this sync gave 6,859,296 and
3,500,696. Android has fewer because of `follows`: the double apply left a
stale decode behind, and without `follows` Android has 7,537,808. The Ios
count doubles: Ios views can now be dropped, and failed placeholders
paint (the two were not measured apart).

Earlier syncs: `27fb3c4` (2026-11-27) added the retry after a network
failure (`Retry`, the `net` argument of `LoadFailed`, `RetryOnlyAfterAFailure`).
`70cfb39` (2026-11-25) removed Android's deferred start along with source
sets. The load event mask (`loadEventMask`) only skips sending events JS has
no handler for. The lifecycle still emits every one, and the model counts
those.

To see whether anything covered has changed since:

```sh
git diff 63d52ac -- \
  packages/react-native-turbo-image/cpp/include/turboimage/ViewLifecycle.h \
  packages/react-native-turbo-image/cpp/src/ViewLifecycle.cpp \
  packages/react-native-turbo-image/android/src/main/java/com/turboimage/TurboImageView.kt \
  packages/react-native-turbo-image/android/src/main/java/com/turboimage/TurboImageViewManager.kt \
  packages/react-native-turbo-image/android/src/main/java/com/turboimage/loader \
  packages/react-native-turbo-image/ios/Fabric/TurboImageComponentView.mm \
  packages/react-native-turbo-image/ios/LoaderAPI/include/TIImageLoading.h \
  packages/react-native-turbo-image/ios/Nuke/NukeImageLoader.swift
```

Move that commit forward (here, and in the command above) only after you have
read the diff and confirmed, operator by operator, that the model still
describes the code at the new commit. A passing run alone does not show that.

## Does my change touch it?

Yes, if it changes any of these in the files above:

- anything in `ViewLifecycle.h` / `ViewLifecycle.cpp`: a field (`showing`,
  `inFlight`, `lastToken`, `placeholderGeneration`), a step, or the effects a
  step returns and their order;
- how a view carries an effect out (`perform` / `perform:step:`), or a
  view field the model names: `handle` / `_task`, `loadedFor` /
  `_loadedRequest`, `needsPlaceholder`, `recyclingKeyChanged`, `_recycled`;
- when or whether an image or placeholder is set or cleared;
- when a load is started or cancelled, or the order of steps inside
  `reload` / `startLoad`;
- when a load event is emitted;
- what happens on drop, recycle, detach or reattach;
- when an adapter may call back (synchronously, after cancel, more than once);
- how a view decides that a load is needed (`loadedFor` / `_loadedRequest`
  compared with the current request), or a new prop that changes what stays
  on screen. A new field of the core's `ImageRequest` is already covered by
  `uri`.

No, if it only changes how a request is built, cache keys, decoding,
processing, progress throttling, Live Text, or event payloads.

## Checking a change

1. Make the code change.
2. Make the same change to the operator the table maps it to, in the code's
   own terms: a removed check is a removed conjunct, a reordered statement is
   a reordered `LET` step. One main-thread run-to-completion in the code is
   one action in the model; if your change splits work across a `post`, a
   dispatch or a coroutine suspension, split the action too. Write the model
   change from the code, before you look at the result.
3. Run `check-view-lifecycle.sh`.
4. Read every result that is not `ok`. The script names the rule that broke
   and the file holding TLC's output, `tmp/tlc/<config>.out`. Its
   counterexample is the shortest path to the broken rule, as a list of full
   states; each `State N: <Action ...>` line names the action that led there,
   so the action names alone give the path step by step. The action names are
   the operators of `verification/view-lifecycle/ViewLifecycle.tla`;
   `verification/view-lifecycle/view.ts` labels the same states and steps in
   plain words ("the source changes", "a placeholder finishes decoding").
   With Claude Code and the pstack plugin, `/pstack:statechart` pointed at the
   spec, the config and `view.ts` writes that path out in plain words, and on
   a pass draws how the view moves between states; the jar it needs is
   `tmp/tlc/tla2tools-v1.7.4.jar`.

### `FAILED`: real bug or wrong model?

Replay the counterexample against the code, one step per action:
`Transaction` is one Fabric transaction with those props, `LoadSucceeds` /
`LoadFails` is the loader's callback for that load, `PlaceholderDecoded` is the
decode's hop back to the main thread, `ViewDropped` / `ViewRecycled` is the
unmount.

- A step cannot happen in the code (for example, the model lets a callback
  run where the code has already returned): the model is wrong. Fix the
  model, say what was wrong, rerun.
- Every step can happen: it is a bug in the change. Fix the code. Do not
  weaken the rule, raise a guard in the model that the code does not have, or
  move the rule into a `Finding-*.cfg` to get a green run.

### `CHANGED`: a known finding no longer reproduces

Either the code fixed it or the model drifted. If the code fixed it (check by
replaying the old path, written out under Known findings), move the rule into
`Android.cfg` / `Ios.cfg`, delete the `Finding-*.cfg`, remove it from the list
in `check-view-lifecycle.sh`, and delete the finding below.

### After a pass on an intended change

A model can lose the ability to fail. Break your new code's counterpart in the
model the way the rule guards against, see `check-view-lifecycle.sh` report `FAILED`, then
undo the break. These breaks have each been shown to trip their rule:

| Break in the model | Rule that catches it |
| --- | --- |
| `LoadSucceeded`: drop the `t1.token # id` guard | `NoWrongImage` (Ios; Android relies on `HonoursCancel`) |
| `ApplyPlaceholder`: do not blank the screen when there is no hash | `PlaceholderIsCurrent` (both) |
| `PerformCancel`: do not cancel the load (`CancelLoad` removed) | `NoWrongImage` (Android) |
| `Reload`: drop `~rkChanged` | `PreviousImageOnlyForSameKey` |
| `Allowed`: allow a placeholder over a loaded image | `LoadedImageStays` |
| `Fail`: do not blank the screen | `FailedViewIsEmpty` |
| `Reload`: no "cancelled" completion for a superseded load | `EventsBalanced` |
| `LoadFailed`: leave `token` set | `WaitsOnlyForRunningLoad` |
| `PlaceholderDecoded`: drop the `d.gen = t.gen` check | `NoStalePlaceholderPaint` |
| `PlaceholderDecoded`: drop the `Allowed(t)` check | `LoadedImageStays` |
| `Reload`: leave a running upgrade alone | `UpgradeOnlyOverLoadedImage` (Ios) |
| `ViewGrows`: count the upgrade as an onStart | `EventsBalanced` (Ios) |
| `ViewGrows`: start over any `showing`, not only `"loaded"` | `UpgradeOnlyOverLoadedImage` (Ios) |
| `ApplyPlaceholder`, `"shown"`: paint before the `Allowed` check | `FailedViewIsEmpty` (Ios; the shortest path is a failure, not a loaded image) |
| `Reload`: leave `retryable` set | `RetryOnlyAfterAFailure` (Ios) |
| `Retry`: leave `retryable` set | `RetryOnlyAfterAFailure` (Ios) |
| `Retry`: no onStart for the new load | `EventsBalanced` (Ios) |
| `Transaction`: a `showPlaceholderOnFailure`-only change re-applies nothing, even over a failure | `FailedViewIsEmpty` (Ios, 2026-11-28) |
| `PlaceholderDecoded`: a failed placeholder clears the screen without the checks | `LoadedImageStays` (Ios) |
| `Drop`: do not cancel the load | `DroppedViewLoadsNothing` (both) |

`scripts/check-view-lifecycle-breaks.py` runs every row. Every row passed
on 2026-12-22 against the model at `63d52ac`. Two rows trip a different rule first
under the full config (`Fail`: `NoWrongImage`; `LoadFailed`: `EventsBalanced`)
and their named rule when it is checked alone. One break no longer trips anything, by
design: keeping the adapter's handle after a load that finished inside
`load()`. The views used to treat a held handle as "a load is in flight";
the core's token says that now, and a stale handle is only ever cancelled,
which is a no-op.

Then update the coverage table if functions moved, and move the sync commit.

## Known findings

None at present. A new one gets a `Finding-<name>.cfg` that is expected to
fail (listed in `check-view-lifecycle.sh`) and a paragraph here with the path to it, so the
main configs stay green and a fix is noticed.

Fixed, for the record: a placeholder removed from the props stayed on screen
until the load ended (now cleared in `applyPlaceholder`), and an iOS adapter
completing inside `loadImageWithRequest:` got a second, "cancelled"
`onCompletion` on the next reload (now the lifecycle's `inFlight` token).

## Scope: what a pass means

A pass says the rules hold for the **model**, in every interleaving, within
these bounds and assumptions. It is not a proof about the compiled apps.

A synchronous image placeholder (`SyncPlaceholder`) adds no states the
asynchronous one does not reach (the Ios count is the same with it, checked
again on 2026-12-22), which is
the point: painting inside the effect list is the same as painting right
after it.

Bounds: one view; at most 4 prop transactions (recycles count) and 3 loads per
run; two sources plus "none/invalid"; two recycling keys; two placeholder
hashes plus none; `showPlaceholderOnFailure` either way, and a transaction may change it.

Assumptions:

- Everything the view does runs on the main thread, so a transaction, a
  callback and a posted block never interleave with each other.
- Android: Coil paints the `ImageView` and calls the listener's `onSuccess`
  in one main-thread run, and a disposed request never paints or calls back
  (`HonoursCancel = TRUE`). The Android rules **depend** on that: with
  `HonoursCancel = FALSE`, `NoWrongImage` breaks, because Coil's target
  paints without asking the view. The iOS rules do not depend on it
  (`Ios.cfg` runs with `HonoursCancel = FALSE`).
- A loader calls back at most once per load.

Left out:

- The `memoryCacheKey` placeholder (a synchronous memory lookup).
- Coil cancelling a request on detach and restarting it on reattach, and
  `CoilImageLoaderAdapter`'s `completed` / `dispose` handling of that. Coil
  reports that cancel when the first download's body ends, not at the
  detach. The adapter ignores it, so the load keeps going under the same
  token until it completes or the view cancels it.
- Progress events, cross-fades, Live Text, event payloads.
- Whether a load ever finishes (liveness): only "nothing bad happens" rules.
- Several views sharing one loader, and anything inside Coil or Nuke.
- That the C++, Kotlin and ObjC++ match the model. That is checked by
  reading, which is what the coverage table and the sync commit are for.
