--------------------------- MODULE ViewLifecycle ---------------------------
(***************************************************************************)
(* One <TurboImage> native view, from the props React hands it to what is  *)
(* on screen and which load events JS has seen.                            *)
(*                                                                         *)
(* The decisions are made in one place, the C++ core, and each view      *)
(* carries out the effects it returns:                                     *)
(*                                                                         *)
(*   core     packages/react-native-turbo-image/cpp/src/                   *)
(*            ViewLifecycle.cpp (turboimage::ViewLifecycle)                *)
(*   android  .../android/src/main/java/com/turboimage/TurboImageView.kt   *)
(*   ios      .../ios/Fabric/TurboImageComponentView.mm                    *)
(*                                                                         *)
(* Every operator below names the function it stands for. An operator is   *)
(* a core step together with the view carrying out its effects (`perform`  *)
(* in both views), since both happen in one main-thread run. The platforms *)
(* differ in one place only, chosen by the `Platform` constant: who puts   *)
(* a loaded image on screen (see LoadSucceeded).                           *)
(*                                                                         *)
(* What counts as one step. Everything the view does runs on the main      *)
(* thread, so each of these runs to its end before the next starts, and is *)
(* one action here:                                                        *)
(*   - one Fabric transaction: all prop setters, then onTransactionEnd     *)
(*     (android) / updateProps then finalizeUpdates (ios), and on ios a    *)
(*     light/dark switch that rebuilds a dynamic tint's request;           *)
(*   - one loader callback (success or failure);                           *)
(*   - one placeholder decode posting its result back to the main thread;  *)
(*   - the view being dropped (both) or recycled (ios);                    *)
(*   - the view growing past its image, which may start an upgrade;        *)
(*   - the app returning to the foreground, which may retry a failed load. *)
(* A callback the loader makes *inside* load() (a memory-cache hit) runs   *)
(* in the middle of the transaction that started the load, and is modelled *)
(* there (the `sync` argument).                                            *)
(***************************************************************************)
EXTENDS Naturals, Integers, FiniteSets

CONSTANTS
  Platform,         \* "android" or "ios"
  SyncComplete,     \* TRUE: the loader may call back inside load().
                    \*   Both adapters do, for a memory-cache hit (Coil inside
                    \*   enqueue; Nuke inside loadImageWithRequest).
  HonoursCancel,    \* TRUE: a cancelled load never calls back (seam contract).
                    \*   FALSE: it may, so only the view's own guard protects it.
  SyncPlaceholder,  \* TRUE: a placeholder may arrive inside the step that asked
                    \*   for it. A hash decode never does (it is posted back);
                    \*   an image placeholder (`placeholder.uri`) is loaded
                    \*   through the adapter, and a memory hit may call back
                    \*   inside loadPlaceholder / loadImageWithRequest. An
                    \*   unusable `placeholder.uri` fails inside the step.
  MaxLoads,         \* bound: loads started in one run
  MaxTransactions   \* bound: prop transactions (and recycles) in one run

ASSUME Platform \in {"android", "ios"}

\* The request-defining props collapse to `uri`: both views compare the
\* whole request (the core's ImageRequest; on android plus allowHardware)
\* with the one the current load was started for, so every one of them does
\* the same single thing, start a new load.
NoUri  == "none"        \* no source, or one the C++ core rejects
Uris   == {"a", "b"}
Keys   == {"k0", "k1"}  \* recyclingKey; k0 is "unset"
NoHash == "none"
\* Placeholders that arrive later: a blurhash / thumbhash decode, or an image
\* placeholder's load (the core's PlaceholderKind::Hash for both).
Hashes == {"h1", "h2"}

\* How a placeholder the step asks for arrives: "later" (a decode posted
\* back, or an image placeholder's load calling back later: PlaceholderDecoded),
\* or inside the step, "shown" (a memory hit) or "failed" (an unusable
\* `placeholder.uri`, which shows no placeholder).
PhArrivals == IF SyncPlaceholder THEN {"later", "shown", "failed"} ELSE {"later"}

Blank          == [kind |-> "blank", of |-> "-"]
Image(u)       == [kind |-> "image", of |-> u]
Placeholder(h) == [kind |-> "placeholder", of |-> h]

VARIABLE s   \* the whole state, as one record (fields listed in Init)

Start(showOnFailure) ==
  [ mounted         |-> TRUE,
    \* props as of the last transaction
    uri             |-> NoUri,
    rkey            |-> "k0",
    hash            |-> NoHash,
    spof            |-> showOnFailure,   \* showPlaceholderOnFailure (a prop)
    \* turboimage::ViewLifecycle's fields
    \* `showing`: "none" (NoImage), "previous", "loaded", "failed"
    showing         |-> "none",
    gen             |-> 0,               \* placeholderGeneration
    token           |-> 0,               \* inFlight
    upToken         |-> 0,               \* upgrading: a silent reload at a
                                         \*   larger size, no events
    retryable       |-> FALSE,           \* retryable: the failed load was a
                                         \*   network failure, not yet retried
    \* the view's own: android `handle`, ios `_task`
    handle          |-> 0,
    \* android `loadedFor != null`, ios `_loadedRequest.has_value()`: a load
    \* has been started for some request since the view was made (or recycled)
    started         |-> FALSE,
    \* what the user sees
    screen          |-> Blank,
    \* the loader: every load ever started, and its state
    loads           |-> [i \in 1..MaxLoads |-> [uri |-> NoUri, st |-> "free", up |-> FALSE]],
    nloads          |-> 0,
    \* placeholder decodes running off the main thread
    decodes         |-> {},
    \* what JS has seen: onStart events not yet followed by an onCompletion
    open            |-> 0,
    txns            |-> 0,
    \* ghosts, for the rules only
    keepOK          |-> TRUE,            \* last reload kept the recyclingKey
    stalePaint      |-> FALSE ]          \* a placeholder for old props was painted

Init == s \in {Start(b) : b \in BOOLEAN}

----------------------------------------------------------------------------
(* turboimage::ViewLifecycle, with the view carrying out its effects *)

\* ViewLifecycle::placeholderAllowed
Allowed(t) ==
  CASE t.showing = "none"                   -> TRUE
    [] t.showing \in {"previous", "loaded"} -> FALSE
    [] t.showing = "failed"                 -> t.spof

\* ViewLifecycle::applyPlaceholder, then the view's ClearImage or
\* DecodePlaceholder. `memoryCacheKey` (ShowCachedPlaceholder, a synchronous
\* lookup) is left out.
\*
\* `ph` other than "later": the placeholder arrives inside DecodePlaceholder
\* (an image placeholder that is a memory hit, or an unusable URI). The view
\* then runs placeholderDecoded's check there and then (`showPlaceholder` in
\* both views), against the state the effect list was computed for:
\* placeholderDecoded is const, and DecodePlaceholder is the last effect in
\* any list that touches the screen, so nothing after it undoes the paint.
\* A placeholder that fails still paints: nothing, over whatever older
\* placeholder was there.
ApplyPlaceholder(t, ph) ==
  LET t1 == [t EXCEPT !.gen = @ + 1] IN
  \* Over a failure the flag alone let a placeholder show; now off, clear it.
  IF ~Allowed(t1) THEN IF t1.showing = "failed" THEN [t1 EXCEPT !.screen = Blank] ELSE t1
  \* No hash: whatever is shown is a placeholder the props dropped; clear it.
  ELSE IF t1.hash = NoHash THEN [t1 EXCEPT !.screen = Blank]
  ELSE IF ph = "shown"  THEN [t1 EXCEPT !.screen = Placeholder(t1.hash)]
  ELSE IF ph = "failed" THEN [t1 EXCEPT !.screen = Blank]
  ELSE [t1 EXCEPT !.decodes = @ \cup {[gen |-> t1.gen, hash |-> t1.hash]}]

\* ViewLifecycle::fail. `follows`: the caller applies the placeholder next
\* (`placeholderFollows`, true from reload, whose transaction always
\* applies it), so fail only clears the previous image.
Fail(t, ph, follows) ==
  LET had == t.showing = "previous"
      t1  == [t EXCEPT !.showing = "failed"] IN
  IF ~t1.spof THEN [t1 EXCEPT !.gen = @ + 1, !.screen = Blank]
  ELSE IF had /\ follows THEN [t1 EXCEPT !.screen = Blank]
  ELSE IF had THEN ApplyPlaceholder([t1 EXCEPT !.screen = Blank], ph)
  ELSE t1

\* The loader's side of LoadHandle.cancel() / [task cancel]: idempotent, and
\* a no-op for a load that has already finished.
CancelLoad(t, id) ==
  IF id # 0 /\ t.loads[id].st = "running"
    THEN [t EXCEPT !.loads[id].st = "cancelled"]
    ELSE t

\* The view carrying out CancelLoad: `handle?.cancel(); handle = null`.
PerformCancel(t) == [CancelLoad(t, t.handle) EXCEPT !.handle = 0]

\* The loader calls back with success for load `id`:
\* ViewLifecycle::loadSucceeded, then DeliverSuccess and EmitCompleted.
\*
\* The one platform difference. android: Coil's target paints the ImageView
\* itself (KeepCurrentImageTarget) before the listener runs, so the paint
\* happens whatever the lifecycle says of the token. ios: the view paints,
\* and only as the DeliverSuccess effect.
LoadSucceeded(t, id) ==
  LET t0 == [t EXCEPT !.loads[id].st = "done"]
      t1 == IF Platform = "android"
              THEN [t0 EXCEPT !.screen = Image(t0.loads[id].uri)]
              ELSE t0 IN
  IF t1.upToken = id
    \* ViewLifecycle::upgradeSucceeded: the sharper copy, and no events.
    \* (ios: the view paints it; android: Coil already has.)
    THEN [t1 EXCEPT !.upToken = 0, !.handle = 0, !.screen = Image(t1.loads[id].uri)]
  ELSE IF t1.token # id THEN t1   \* not in flight: no effects
  ELSE [t1 EXCEPT !.token = 0, !.handle = 0, !.showing = "loaded",
                  !.screen = Image(t1.loads[id].uri),
                  !.open = @ - 1]            \* onSuccess, onCompletion

\* The loader calls back with a failure: ViewLifecycle::loadFailed, then
\* DeliverFailure, fail's effects and EmitCompleted. Nothing is painted
\* (KeepCurrentImageTarget.onError paints nothing on android).
\* `net`: loadFailed marks the failure retryable: a `network` code for a
\* remote source (`remoteSource`, from `isRemoteSource`). A local source's
\* I/O failure is `network` with `net` false. Free here, so both cases run.
LoadFailed(t, id, ph, net) ==
  LET t1 == [t EXCEPT !.loads[id].st = "done"] IN
  \* ViewLifecycle::upgradeFailed: the image already shown stays, silently.
  IF t1.upToken = id THEN [t1 EXCEPT !.upToken = 0, !.handle = 0]
  ELSE IF t1.token # id THEN t1
  ELSE [Fail([t1 EXCEPT !.token = 0, !.handle = 0, !.retryable = net], ph, FALSE)
          EXCEPT !.open = @ - 1]             \* onFailure, onCompletion

NewLoad(t, st) ==
  LET id == t.nloads + 1 IN
  [t EXCEPT !.nloads = id,
            !.loads[id] = [uri |-> t.uri, st |-> st, up |-> FALSE],
            !.open = @ + 1]   \* onStart

\* ViewLifecycle::reload with the view carrying out its effects, the last
\* of which (StartLoad) is startLoad() / startLoad:token: in the views.
Reload(t, rkChanged, sync, ph) ==
  LET \* a load in flight is superseded: CancelLoad, EmitCancelled. An
      \* upgrade (never at the same time as a load) only CancelLoad.
      \* `retryable = 0`: a new request makes the old failure moot.
      tr == [t EXCEPT !.retryable = FALSE]
      t0 == IF tr.upToken = 0 THEN tr ELSE [PerformCancel(tr) EXCEPT !.upToken = 0]
      t1 == IF t0.token = 0 THEN t0
            ELSE [PerformCancel(t0) EXCEPT !.token = 0, !.open = @ - 1]
      \* what stays on screen while the new load runs
      holdsImage == t1.showing \in {"loaded", "previous"}
      keep == holdsImage /\ ~rkChanged /\ t1.screen.kind # "blank"
      t2 == [t1 EXCEPT !.showing = IF keep THEN "previous" ELSE "none",
                       !.screen  = IF keep THEN @ ELSE Blank,
                       !.keepOK  = ~rkChanged] IN
  IF t2.uri = NoUri
    THEN Fail(t2, ph, TRUE)   \* DeliverInvalidRequest: onFailure + onCompletion, no onStart
    ELSE LET id == t2.nloads + 1
             t3 == [NewLoad(t2, "running") EXCEPT !.token = id]
             \* loader.load(...): a memory-cache hit calls back in here
             t4 == IF sync THEN LoadSucceeded(t3, id) ELSE t3 IN
         \* `if (lifecycle.isInFlight(token)) handle = thisHandle`
         IF t4.token = id THEN [t4 EXCEPT !.handle = id] ELSE t4

\* ViewLifecycle::drop (android onDropViewInstance, ios invalidate):
\* CancelLoad if a load is in flight, and any decode is dropped. Nothing is
\* cleared.
Drop(t) ==
  [(IF t.token = 0 /\ t.upToken = 0 THEN t ELSE PerformCancel(t))
     EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.retryable = FALSE]

\* ViewLifecycle::recycle (ios prepareForRecycle): as Drop, and the view is
\* cleared and reset for its next life.
Recycle(t) ==
  [(IF t.token = 0 /\ t.upToken = 0 THEN t ELSE PerformCancel(t))
     EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.screen = Blank, !.showing = "none",
            !.retryable = FALSE]

----------------------------------------------------------------------------
(* Actions *)

\* One Fabric transaction that changes at least one modelled prop.
\* android: the setters, then onTransactionEnd(). ios: updateProps, then
\* finalizeUpdates. Both: reload if a request prop changed, then
\* applyPlaceholder. ios traitCollectionDidChange: is this step with only
\* the request changed: a light/dark switch re-resolves a dynamic `tint`
\* or `monochrome` colour, then reloadIfRequestChanged and applyPlaceholder.
Transaction(u, k, h, f, sync, ph) ==
  LET \* The views compare the whole request with the one the current load
      \* was started for, and always load for a view's first props.
      needsReload == u # s.uri \/ ~s.started
      rkChanged   == k # s.rkey
      needsPh     == h # s.hash \/ needsReload
      \* showPlaceholderOnFailure alone: showPlaceholderOnFailureChanged,
      \* which re-applies only over a failure (it decides nothing else).
      spofOnly    == f # s.spof /\ ~needsPh
      t0 == [s EXCEPT !.uri = u, !.rkey = k, !.hash = h, !.spof = f,
                      !.txns = @ + 1, !.started = TRUE]
      t1 == IF ~needsReload THEN t0 ELSE Reload(t0, rkChanged, sync, ph)
      t2 == IF needsPh \/ (spofOnly /\ t1.showing = "failed")
              THEN ApplyPlaceholder(t1, ph) ELSE t1 IN
  /\ s.mounted
  /\ s.txns < MaxTransactions
  /\ needsReload \/ rkChanged \/ h # s.hash \/ f # s.spof
  /\ (needsReload /\ u # NoUri) => s.nloads < MaxLoads
  /\ sync => (SyncComplete /\ needsReload /\ u # NoUri)
  /\ s' = t2

PropsChange ==
  \E u \in Uris \cup {NoUri}, k \in Keys, h \in Hashes \cup {NoHash},
     f, sync \in BOOLEAN, ph \in PhArrivals : Transaction(u, k, h, f, sync, ph)

CanCallBack(id) ==
  \/ s.loads[id].st = "running"
  \/ ~HonoursCancel /\ s.loads[id].st = "cancelled"

LoadSucceeds ==
  \E id \in 1..MaxLoads :
    /\ CanCallBack(id)
    /\ s' = LoadSucceeded(s, id)

LoadFails ==
  \E id \in 1..MaxLoads, ph \in PhArrivals, net \in BOOLEAN :
    /\ CanCallBack(id)
    /\ s' = LoadFailed(s, id, ph, net)

\* The `mainHandler.post { ... }` at the end of decodePlaceholder (android),
\* its dispatch back to the main queue (ios), or an image placeholder's
\* load calling back: `showPlaceholder`, where
\* ViewLifecycle::placeholderDecoded says whether the result may be
\* painted. `ok` false: the decode or load failed, and the view paints
\* nothing over the older placeholder.
PlaceholderDecoded ==
  \E d \in s.decodes, ok \in BOOLEAN :
    LET t == [s EXCEPT !.decodes = @ \ {d}] IN
    s' = IF d.gen = t.gen /\ Allowed(t)
           THEN IF ok THEN [t EXCEPT !.screen = Placeholder(d.hash),
                                     !.stalePaint = @ \/ d.hash # t.hash]
                      ELSE [t EXCEPT !.screen = Blank]
           ELSE t

\* The view's size changed (android onSizeChanged, ios updateLayoutMetrics:),
\* or a load or upgrade just succeeded, and the core's sizing rule
\* (needsLargerDecode) says the image is drawn too large for its pixels:
\* ViewLifecycle::startUpgrade, then the view's startUpgrade() /
\* startUpgrade:. Whether the rule says so is left open: every size is
\* possible, so the model lets the view grow at any moment.
\* Like a load, a memory-cache hit may call back inside load().
ViewGrows(sync) ==
  LET id == s.nloads + 1
      t0 == [s EXCEPT !.nloads = id, !.upToken = id,
                      !.loads[id] = [uri |-> s.uri, st |-> "running", up |-> TRUE]]
      t1 == IF sync THEN LoadSucceeded(t0, id) ELSE t0 IN
  /\ s.mounted
  \* startUpgrade's guard: over a loaded image, with nothing in flight
  /\ s.showing = "loaded" /\ s.token = 0 /\ s.upToken = 0
  /\ s.nloads < MaxLoads
  /\ sync => SyncComplete
  \* `if (lifecycle.isUpgrading(token)) handle = thisHandle`
  /\ s' = IF t1.upToken = id THEN [t1 EXCEPT !.handle = id] ELSE t1

\* The app returned to the foreground (android onHostResume, ios
\* appWillEnterForeground), or a network failure of a load begun before a
\* trip to the background just landed with the app in the foreground (the
\* end of the failure callback in both views): retryFailedLoad, i.e. the
\* view's guard (`mayRetry` / `_lifecycle.retryable`, and a request was
\* loaded), then ViewLifecycle::retry and its effects. The second case runs
\* in the failure's own main-thread run; as a separate action here it is
\* allowed at more moments than the code allows it, never fewer.
Retry(sync, ph) ==
  LET \* ViewLifecycle::retry: loading again, as after a reload of a view
      \* with no image; the placeholder the failure removed comes back.
      t0 == [s EXCEPT !.retryable = FALSE, !.showing = "none"]
      t1 == IF ~t0.spof THEN ApplyPlaceholder(t0, ph) ELSE t0
      \* StartLoad, last: startLoad() / startLoad:token: for the request
      \* that failed, which is the current `uri` (a changed uri reloads).
      id == t1.nloads + 1
      t2 == [NewLoad(t1, "running") EXCEPT !.token = id]
      t3 == IF sync THEN LoadSucceeded(t2, id) ELSE t2 IN
  /\ s.mounted
  /\ s.started
  \* the core's guard
  /\ s.retryable /\ s.showing = "failed" /\ s.token = 0 /\ s.upToken = 0
  /\ s.nloads < MaxLoads
  /\ sync => SyncComplete
  \* `if (lifecycle.isInFlight(token)) handle = thisHandle`
  /\ s' = IF t3.token = id THEN [t3 EXCEPT !.handle = id] ELSE t3

\* android: TurboImageViewManager.onDropViewInstance -> drop(). ios:
\* invalidate -> drop(), which RN calls instead of prepareForRecycle for a
\* view it will not reuse. The view is gone for good, and JS no longer
\* listens.
ViewDropped ==
  /\ s.mounted
  /\ s' = [Drop(s) EXCEPT !.mounted = FALSE, !.open = 0]

\* ios: prepareForRecycle. The view goes back to Fabric's pool and is
\* remounted for another component; `_recycled` makes the next updateProps
\* compare with the default props, which is what resetting them here does.
ViewRecycled ==
  /\ Platform = "ios"
  /\ s.mounted   \* never after invalidate
  /\ s.txns < MaxTransactions
  /\ s' = [Recycle(s) EXCEPT
             !.started = FALSE,
             !.uri = NoUri, !.rkey = "k0", !.hash = NoHash,
             !.open = 0, !.keepOK = TRUE, !.txns = @ + 1]

Next ==
  \/ PropsChange
  \/ \E sync \in BOOLEAN : ViewGrows(sync)
  \/ \E sync \in BOOLEAN, ph \in PhArrivals : Retry(sync, ph)
  \/ LoadSucceeds
  \/ LoadFails
  \/ PlaceholderDecoded
  \/ ViewDropped
  \/ ViewRecycled

Spec == Init /\ [][Next]_s

----------------------------------------------------------------------------
(* Rules *)

\* The load the view is waiting for.
Tracked == s.token

\* An image on screen is the one the current source names, or the previous
\* one, kept on purpose while its replacement loads.
NoWrongImage ==
  s.screen.kind = "image" =>
    \/ s.showing = "loaded" /\ s.screen.of = s.uri
    \/ s.showing = "previous"

\* The previous image is kept only across a reload that left recyclingKey
\* alone, only while that reload's load is running, and it is an image.
\* (A dropped android view is exempt: drop() stops its load and leaves the
\* flag as it was, on a view nobody will see again.)
PreviousImageOnlyForSameKey ==
  (s.mounted /\ s.showing = "previous") =>
    s.keepOK /\ Tracked # 0 /\ s.screen.kind = "image"

\* Once the load has succeeded, its image is what is on screen: no
\* placeholder and no other load's image replaces it.
LoadedImageStays ==
  s.showing = "loaded" => s.screen = Image(s.uri)

\* After a failed load, without showPlaceholderOnFailure, the view is empty.
FailedViewIsEmpty ==
  (s.showing = "failed" /\ ~s.spof) => s.screen.kind = "blank"

\* JS has seen exactly one onStart without its onCompletion while the view
\* waits for a load, and none otherwise. (The spinner in src/index.tsx is
\* driven by this pair.)
EventsBalanced ==
  s.open = IF Tracked # 0 THEN 1 ELSE 0

\* The load the view waits for, and an upgrade it waits for, can still call
\* back.
WaitsOnlyForRunningLoad ==
  /\ Tracked # 0 => s.loads[Tracked].st = "running"
  /\ s.upToken # 0 => s.loads[s.upToken].st = "running"

\* An upgrade only ever runs over the current source's loaded image, so the
\* sharper copy it brings replaces the same picture.
UpgradeOnlyOverLoadedImage ==
  s.upToken # 0 =>
    /\ s.showing = "loaded"
    /\ s.loads[s.upToken].uri = s.uri

\* A failure is retryable only while the view shows it, with nothing
\* running, so a retry never starts beside a load or replaces an image.
RetryOnlyAfterAFailure ==
  s.retryable => s.showing = "failed" /\ s.token = 0 /\ s.upToken = 0

\* A dropped view has no load left running: drop() cancelled the load or
\* upgrade in flight, and nothing starts on it again.
DroppedViewLoadsNothing ==
  ~s.mounted => \A i \in 1..MaxLoads : s.loads[i].st # "running"

\* A placeholder decoded for props the view no longer has is never painted.
NoStalePlaceholderPaint == ~s.stalePaint

\* The placeholder on screen is the one the props name, or the old one for
\* the moment it takes the new one to decode. (A dropped android view is
\* exempt, as above: drop() drops the decode it was waiting for, on a view
\* nobody will see again.)
PlaceholderIsCurrent ==
  (s.mounted /\ s.screen.kind = "placeholder") =>
    \/ s.screen.of = s.hash
    \/ \E d \in s.decodes : d.gen = s.gen

=============================================================================
