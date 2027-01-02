// `TurboImageComponentView` with a fake loader and the real core: when it
// loads and what it asks for. iOS twin of TurboImageViewTest.kt. Driven in
// Fabric's order (props, layout, finalizeUpdates). There is no React
// instance, so the view sends its events to the tests' sink instead.
// TODO: hash placeholders, `recyclingKey` and Live Text.

#import <XCTest/XCTest.h>

#import <React/RCTBridgeModule.h>
#import <React/RCTComponentViewProtocol.h>
#import <React/RCTUtils.h>
#import <TurboImage/TIImageLoaderRegistry+Testing.h>
#import <react/renderer/components/TurboImageSpec/Props.h>

using namespace facebook::react;

/// The cache module's `prefetch` (its class is private to the pod).
@interface NSObject (TIPrefetching)
- (void)prefetch:(NSArray *)sources
     cachePolicy:(NSString *)cachePolicy
         resolve:(RCTPromiseResolveBlock)resolve
          reject:(RCTPromiseRejectBlock)reject;
@end

/// The view's sink for tests (TurboImageComponentView.mm): with one set,
/// each event goes there as JS would see it instead of to Fabric.
@interface UIView (TIEventSinkForTesting)
- (void)setEventSinkForTesting:(nullable void (^)(NSString *name,
                                                  NSDictionary<NSString *, id> *payload))sink;
@end

#pragma mark - Fake loader

/// One load the view started. Finishes when the test says so.
@interface TIFakeLoad : NSObject <TIImageLoadTask>
@property(nonatomic, readonly) TIImageRequest *request;
@property(nonatomic, readonly) BOOL cancelled;
@end

@implementation TIFakeLoad {
  TIImageLoadProgress _progress;
  TIImageLoadCompletion _completion;
}

- (instancetype)initWithRequest:(TIImageRequest *)request
                     completion:(TIImageLoadCompletion)completion {
  return [self initWithRequest:request progress:nil completion:completion];
}

- (instancetype)initWithRequest:(TIImageRequest *)request
                       progress:(nullable TIImageLoadProgress)progress
                     completion:(TIImageLoadCompletion)completion {
  if ((self = [super init])) {
    _request = request;
    _progress = [progress copy];
    _completion = [completion copy];
  }
  return self;
}

/// Reports bytes through the view's progress block. Without one (the view
/// asked for no progress) there is nothing to report to, as with Nuke.
- (void)reportProgress:(int64_t)completed total:(int64_t)total {
  if (_progress != nil) {
    _progress(completed, total);
  }
}

- (void)cancel {
  _cancelled = YES;
}

/// Delivers a still of `pixels` (scale 1, so points are pixels).
- (void)succeedWithPixels:(CGSize)pixels {
  [self succeedWithPixels:pixels animation:nil];
}

- (void)succeedWithPixels:(CGSize)pixels animation:(nullable id)animation {
  NSAssert(!_cancelled, @"a cancelled load cannot succeed");
  UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
  format.scale = 1;
  UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:pixels format:format]
      imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.systemTealColor setFill];
        [context fillRect:CGRectMake(0, 0, pixels.width, pixels.height)];
      }];
  _completion(image, animation, NO, TIImageCacheTypeUncached, nil);
}

/// Calls back despite a cancel (forbidden); the view must ignore it.
- (void)deliverDespiteCancelWithPixels:(CGSize)pixels {
  _cancelled = NO;
  [self succeedWithPixels:pixels];
  _cancelled = YES;
}

- (void)fail {
  [self failWithCode:TIImageLoadErrorNetwork];
}

- (void)failWithCode:(TIImageLoadErrorCode)code {
  NSAssert(!_cancelled, @"a cancelled load cannot fail");
  _completion(nil, nil, NO, TIImageCacheTypeUncached,
              [NSError errorWithDomain:TIImageLoadErrorDomain code:code userInfo:nil]);
}

@end

/// The tests' sources all live here; see `-[TIFakeLoader loads]`.
static NSString *const kTestHost = @"images.example.com";

/// Loads finish when the test says so; never after a cancel.
@interface TIFakeLoader : NSObject <TIImageLoading>
/// Loads of the tests' own sources (`kTestHost`). The host app's views share
/// the registry and see the tests' app-state notifications too: on a cold
/// install without the fixture server, the Home screen's image has failed
/// with `network` by the first test, and retries on each return to the
/// foreground. Those loads are taken but never recorded or finished.
@property(nonatomic, readonly) NSMutableArray<TIFakeLoad *> *loads;
/// What the cache module asked to prefetch, and each one's completion, at
/// the same index. A prefetch finishes only when a test calls its completion.
@property(nonatomic, readonly) NSMutableArray<TIImageRequest *> *prefetches;
@property(nonatomic, readonly) NSMutableArray<void (^)(BOOL)> *prefetchCompletions;
/// Every `setPlaybackEnabled:inImageView:`, as (image view, enabled).
@property(nonatomic, readonly) NSMutableArray<NSArray *> *playback;
@end

@implementation TIFakeLoader

- (instancetype)init {
  if ((self = [super init])) {
    _loads = [NSMutableArray new];
    _prefetches = [NSMutableArray new];
    _prefetchCompletions = [NSMutableArray new];
    _playback = [NSMutableArray new];
  }
  return self;
}

- (id<TIImageLoadTask>)loadImageWithRequest:(TIImageRequest *)request
                                   progress:(TIImageLoadProgress)progress
                                 completion:(TIImageLoadCompletion)completion {
  TIFakeLoad *load = [[TIFakeLoad alloc] initWithRequest:request
                                                progress:progress
                                              completion:completion];
  if ([request.url.host isEqualToString:kTestHost]) {
    [_loads addObject:load];
  }
  return load;
}

- (UIImageView *)makeImageView {
  return [UIImageView new];
}

- (void)displayImage:(UIImage *)image animation:(id)animation inImageView:(UIImageView *)imageView {
  imageView.image = image;
}

- (id<TIImageLoadTask>)prefetchRequest:(TIImageRequest *)request
                            completion:(void (^)(BOOL))completion {
  [_prefetches addObject:request];
  [_prefetchCompletions addObject:completion];
  return [[TIFakeLoad alloc] initWithRequest:request
                                  completion:^(UIImage *, id, BOOL, TIImageCacheType, NSError *){
                                  }];
}
- (id<TIImageLoadTask>)imageSizeForRequest:(TIImageRequest *)request
                                completion:(void (^)(CGSize, NSError *))completion {
  return [[TIFakeLoad alloc] initWithRequest:request
                                  completion:^(UIImage *, id, BOOL, TIImageCacheType, NSError *){
                                  }];
}
- (void)removeCachedImageForRequest:(TIImageRequest *)request {
}
- (void)setPlaybackEnabled:(BOOL)enabled inImageView:(UIImageView *)imageView {
  [_playback addObject:@[ imageView, @(enabled) ]];
}
- (void)cachedFilePathForRequest:(TIImageRequest *)request
                      completion:(void (^)(NSString *))completion {
  completion(nil);
}
- (void)clearMemoryCache {
}
- (void)clearDiskCache {
}
- (UIImage *)memoryCachedImageForKey:(NSString *)cacheKey {
  return nil;
}

@end

#pragma mark - Tests

static NSString *const kURL = @"https://images.example.com/photos/harbour.jpg";

@interface TurboImageViewTests : XCTestCase
@end

@implementation TurboImageViewTests {
  id<TIImageLoading> _previousLoader;
  TIFakeLoader *_loader;
  UIView<RCTComponentViewProtocol> *_view;
  std::shared_ptr<const TurboImageViewProps> _props;
  LayoutMetrics _layout;
  CGFloat _scale;
  /// What JS heard from `_view`, in order: (handler name, `nativeEvent`).
  NSMutableArray<NSArray *> *_events;
}

- (void)setUp {
  // Swap out the app's Nuke adapter; the view reads the registry each load.
  _previousLoader = TIImageLoaderRegistry.sharedLoader;
  _loader = [TIFakeLoader new];
  [TIImageLoaderRegistry setSharedLoaderForTesting:_loader];
  _view = [[NSClassFromString(@"TurboImageComponentView") alloc] initWithFrame:CGRectZero];
  XCTAssertNotNil(_view);
  // Captures the array, not `self`, so the view holds no cycle through the
  // test case.
  NSMutableArray<NSArray *> *events = _events = [NSMutableArray new];
  [_view setEventSinkForTesting:^(NSString *name, NSDictionary<NSString *, id> *payload) {
    [events addObject:@[ name, payload ]];
  }];
  _layout = EmptyLayoutMetrics;
  _scale = RCTScreenScale();
}

- (void)tearDown {
  // Reset the view as Fabric does on reuse, so a failure it was left with
  // is forgotten: it still observes app-state notifications, and would
  // otherwise retry through the next test's fake loader.
  [_view prepareForRecycle];
  _view = nil;
  [TIImageLoaderRegistry setSharedLoaderForTesting:_previousLoader];
}

#pragma mark Paused

/// The loader's playback switch for this view's image view, in call order.
/// The host app's own views share the fake loader, so others are dropped.
- (NSArray<NSNumber *> *)playbackOfThisView {
  NSMutableArray<NSNumber *> *calls = [NSMutableArray new];
  for (NSArray *call in _loader.playback) {
    if ([(UIView *)call[0] isDescendantOfView:_view]) {
      [calls addObject:call[1]];
    }
  }
  return calls;
}

- (void)testPausedTurnsPlaybackOffAndBackOn {
  [self setProps:^(TurboImageViewProps &props) {
    props.paused = true;
  }];
  [self setProps:^(TurboImageViewProps &props) {
    props.paused = false;
  }];

  XCTAssertEqualObjects([self playbackOfThisView], (@[ @NO, @YES ]));
}

- (void)testARecycledViewPlaysAgain {
  [self setProps:^(TurboImageViewProps &props) {
    props.paused = true;
  }];

  [_view prepareForRecycle];

  XCTAssertEqualObjects([self playbackOfThisView].lastObject, @YES);
}

#pragma mark Load events

- (NSArray<NSString *> *)eventNames {
  NSMutableArray<NSString *> *names = [NSMutableArray new];
  for (NSArray *event in _events) {
    [names addObject:event[0]];
  }
  return names;
}

- (NSArray<NSDictionary *> *)payloadsOf:(NSString *)name {
  NSMutableArray<NSDictionary *> *payloads = [NSMutableArray new];
  for (NSArray *event in _events) {
    if ([event[0] isEqualToString:name]) {
      [payloads addObject:event[1]];
    }
  }
  return payloads;
}

/// `loadEventMask` bits, as `index.tsx` sets them from the handlers passed.
static const int kOnStart = 1, kOnSuccess = 2, kOnFailure = 4, kOnCompletion = 8;

/// A 100×100 pt view's first props: the source, plus what `change` sets in
/// the same transaction, as JS sends them. Returns the load it started.
- (TIFakeLoad *)startLoadWith:(void (^)(TurboImageViewProps &props))change {
  [self resize:CGSizeMake(100, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    change(props);
  }];
  XCTAssertEqual(_loader.loads.count, 1u);
  return _loader.loads.lastObject;
}

- (void)succeed:(TIFakeLoad *)load {
  [load succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];
}

- (void)testAViewWithNoHandlersSendsNoLoadEvents {
  [self succeed:[self startLoadWith:^(TurboImageViewProps &props) {
          props.loadEventMask = 0;
        }]];

  XCTAssertEqualObjects([self eventNames], @[]);
}

- (void)testAViewWithEveryHandlerHearsTheWholeLoad {
  [self succeed:[self startLoadWith:^(TurboImageViewProps &props) {
          props.loadEventMask = kOnStart | kOnSuccess | kOnFailure | kOnCompletion;
        }]];

  XCTAssertEqualObjects([self eventNames], (@[ @"onStart", @"onSuccess", @"onCompletion" ]));
  XCTAssertEqualObjects([self payloadsOf:@"onCompletion"].firstObject[@"state"], @"completed");
}

- (void)testOnlyTheHandledEventsAreSent {
  [[self startLoadWith:^(TurboImageViewProps &props) {
    props.loadEventMask = kOnFailure | kOnCompletion;
  }] fail];

  XCTAssertEqualObjects([self eventNames], (@[ @"onFailure", @"onCompletion" ]));
  XCTAssertEqualObjects([self payloadsOf:@"onFailure"].firstObject[@"code"], @"network");
}

/// The mask is read per event, not once per load.
- (void)testAHandlerAddedMidLoadHearsTheRestOfIt {
  TIFakeLoad *load = [self startLoadWith:^(TurboImageViewProps &props) {
    props.loadEventMask = 0;
  }];

  [self setProps:^(TurboImageViewProps &props) {
    props.loadEventMask = kOnCompletion;
  }];
  [self succeed:load];

  XCTAssertEqualObjects([self eventNames], @[ @"onCompletion" ]);
}

#pragma mark Progress

/// `progressEnabled` is false unless JS passes `onProgress`.
- (void)testAViewWithoutProgressEnabledSendsNoProgress {
  TIFakeLoad *load = [self startLoadWith:^(TurboImageViewProps &){
  }];
  [load reportProgress:64000 total:128000];
  [self succeed:load];

  XCTAssertEqualObjects([self eventNames], (@[ @"onStart", @"onSuccess", @"onCompletion" ]));
}

- (void)testAViewWithProgressEnabledSendsProgressEndingAtTheTotal {
  TIFakeLoad *load = [self startLoadWith:^(TurboImageViewProps &props) {
    props.progressEnabled = true;
  }];
  [load reportProgress:64000 total:128000];
  [self succeed:load];

  XCTAssertEqualObjects(
      [self eventNames],
      (@[ @"onStart", @"onProgress", @"onProgress", @"onSuccess", @"onCompletion" ]));
  XCTAssertEqualObjects([self payloadsOf:@"onProgress"], (@[
                          @{@"completed" : @64000, @"total" : @128000},
                          @{@"completed" : @128000, @"total" : @128000},
                        ]));
}

/// The view asks the loader for progress when a load starts, as Android
/// does (`reportProgress`), so a handler added mid-load hears the next load.
- (void)testEnablingProgressMidLoadTakesEffectAtTheNextLoad {
  TIFakeLoad *first = [self startLoadWith:^(TurboImageViewProps &){
  }];

  [self setProps:^(TurboImageViewProps &props) {
    props.progressEnabled = true;
  }];
  [first reportProgress:64000 total:128000];
  XCTAssertEqualObjects([self payloadsOf:@"onProgress"], @[]);

  [self setSource:@"https://images.example.com/photos/lighthouse.jpg"];
  XCTAssertEqual(_loader.loads.count, 2u);
  [_loader.loads[1] reportProgress:64000 total:128000];
  XCTAssertEqualObjects([self payloadsOf:@"onProgress"],
                        (@[ @{@"completed" : @64000, @"total" : @128000} ]));
}

#pragma mark Upgrades

- (void)testAViewThatGrowsPastHalfAgainLoadsItsImageAgain {
  [self showLoadedImage];
  UIImage *shown = [self imageOnScreen];

  [self resize:CGSizeMake(200, 200)];

  XCTAssertEqual(_loader.loads.count, 2u, @"an upgrade starts");
  TIFakeLoad *upgrade = _loader.loads[1];
  XCTAssertEqualObjects(upgrade.request.url, _loader.loads[0].request.url);
  XCTAssertTrue(CGSizeEqualToSize(upgrade.request.decodeSize, [self pixels:CGSizeMake(200, 200)]),
                @"at the view's new size");
  XCTAssertEqual([self imageOnScreen], shown, @"the image stays while it loads");

  [upgrade succeedWithPixels:[self pixels:CGSizeMake(200, 200)]];

  XCTAssertNotEqual([self imageOnScreen], shown);
}

- (void)testGrowingByHalfOrLessKeepsTheImage {
  [self showLoadedImage];

  [self resize:CGSizeMake(150, 150)];  // exactly 1.5x

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testAnImageSmallerThanItsViewIsNeverLoadedAgain {
  // Smaller than the view means it's already the original size.
  [self showLoadedImageOfPixels:CGSizeMake(20, 10)];

  [self resize:CGSizeMake(300, 300)];

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testAnImageNotDecodedForTheViewIsNeverLoadedAgain {
  // With downscaling off the image is decoded at its own size.
  [self setProps:^(TurboImageViewProps &props) {
    props.allowDownscaling = false;
  }];
  [self showLoadedImage];

  [self resize:CGSizeMake(300, 300)];

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testAnAnimatedImageIsNeverLoadedAgain {
  // The player sizes frames itself; a swap would restart it.
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] succeedWithPixels:[self pixels:CGSizeMake(100, 100)] animation:[NSObject new]];

  [self resize:CGSizeMake(300, 300)];

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testAViewThatGrewDuringItsLoadUpgradesWhenTheLoadSucceeds {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];

  [self resize:CGSizeMake(200, 200)];
  XCTAssertEqual(_loader.loads.count, 1u, @"no upgrade beside a load");

  [_loader.loads[0] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];

  XCTAssertEqual(_loader.loads.count, 2u);
}

- (void)testAnUpgradedImageCanBeUpgradedAgain {
  [self showLoadedImage];
  [self resize:CGSizeMake(200, 200)];
  [_loader.loads[1] succeedWithPixels:[self pixels:CGSizeMake(200, 200)]];

  [self resize:CGSizeMake(400, 400)];

  XCTAssertEqual(_loader.loads.count, 3u);
}

- (void)testAFailedUpgradeKeepsTheImageAndIsNotRetried {
  [self showLoadedImage];
  UIImage *shown = [self imageOnScreen];
  [self resize:CGSizeMake(200, 200)];

  [_loader.loads[1] fail];
  [self resize:CGSizeMake(400, 400)];

  XCTAssertEqual([self imageOnScreen], shown);
  XCTAssertEqual(_loader.loads.count, 2u, @"no second attempt for this image");
}

- (void)testANewSourceCancelsAnUpgrade {
  [self showLoadedImage];
  [self resize:CGSizeMake(200, 200)];
  TIFakeLoad *upgrade = _loader.loads[1];

  [self setSource:[kURL stringByAppendingString:@"?other"]];

  XCTAssertTrue(upgrade.cancelled);
  XCTAssertEqual(_loader.loads.count, 3u, @"the new source's load");
}

- (void)testRecyclingTheViewStopsAFadeInProgress {
  // Reused within the fade, the view must not keep dissolving from the
  // previous row's snapshot over its next image.
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];
  XCTAssertGreaterThan([self imageView].layer.animationKeys.count, 0u, @"the image fades in");

  [_view prepareForRecycle];

  XCTAssertEqual([self imageView].layer.animationKeys.count, 0u);
}

// FlashList reusing a row without recycling the native view: a new source
// and `recyclingKey` clear the view, and the fade must not keep dissolving
// the previous row's placeholder over it.
- (void)testANewRecyclingKeyStopsAFadeInProgress {
  static NSString *const kNextRowURL = @"https://images.example.com/photos/lighthouse.jpg";
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];
  XCTAssertGreaterThan([self imageView].layer.animationKeys.count, 0u, @"the image fades in");

  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kNextRowURL.UTF8String);
    props.recyclingKey = "row-2";
  }];

  XCTAssertNil([self imageOnScreen], @"the view cleared");
  XCTAssertEqual([self imageView].layer.animationKeys.count, 0u);
}

- (void)testRecyclingTheViewCancelsAnUpgrade {
  [self showLoadedImage];
  [self resize:CGSizeMake(200, 200)];

  [_view prepareForRecycle];

  XCTAssertTrue(_loader.loads[1].cancelled);
}

#pragma mark Decode size

- (void)testRemovingABorderUpgradesTheImageItOutgrew {
  // The frame stays; the content box grows from 40 to 100 pt.
  [self resize:CGSizeMake(100, 100) contentInset:30];
  [self setSource:kURL];
  [_loader.loads[0] succeedWithPixels:[self pixels:CGSizeMake(40, 40)]];

  [self resize:CGSizeMake(100, 100) contentInset:0];

  XCTAssertEqual(_loader.loads.count, 2u, @"an upgrade starts");
  XCTAssertTrue(
      CGSizeEqualToSize(_loader.loads[1].request.decodeSize, [self pixels:CGSizeMake(100, 100)]));
}

- (void)testABorderedViewIsDecodedForItsContentBox {
  // The image draws inside the border and padding, so it is decoded for that.
  [self resize:CGSizeMake(100, 100) contentInset:10];
  [self setSource:kURL];

  XCTAssertTrue(
      CGSizeEqualToSize(_loader.loads[0].request.decodeSize, [self pixels:CGSizeMake(80, 80)]),
      @"%@", NSStringFromCGSize(_loader.loads[0].request.decodeSize));
}

#pragma mark Dynamic colours

// `tint={PlatformColor('label')}`: the colour is baked into the pixels, so a
// light/dark switch needs a new load although no prop changed.
- (void)testADynamicTintIsProcessedAgainWhenTheAppearanceChanges {
  UITraitCollection *light =
      [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
  UITraitCollection *dark =
      [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
  _view.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
  [self resize:CGSizeMake(100, 100)];
  [light performAsCurrentTraitCollection:^{
    [self setProps:^(TurboImageViewProps &props) {
      props.source.uri = std::string(kURL.UTF8String);
      props.tint = facebook::react::Color(facebook::react::DynamicColor{
          .lightColor = (int32_t)0xFF000000, .darkColor = (int32_t)0xFFFFFFFF});
    }];
  }];
  NSString *lightKey = _loader.loads.lastObject.request.processorKey;
  NSUInteger loadsBefore = _loader.loads.count;

  // What UIKit does on a switch: the view's traits are current for the call.
  _view.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  [dark performAsCurrentTraitCollection:^{
    [self->_view traitCollectionDidChange:light];
  }];

  XCTAssertEqual(_loader.loads.count, loadsBefore + 1, @"the image is tinted again");
  XCTAssertNotEqualObjects(_loader.loads.lastObject.request.processorKey, lightKey);

  // The same appearance again changes no colour, so nothing reloads.
  [dark performAsCurrentTraitCollection:^{
    [self->_view traitCollectionDidChange:dark];
  }];
  XCTAssertEqual(_loader.loads.count, loadsBefore + 1);
}

#pragma mark Image placeholders

static NSString *const kThumbURL = @"https://images.example.com/photos/harbour-thumb.jpg";

/// A 100 pt view loading `kURL` with `kThumbURL` as its placeholder.
- (void)setSourceWithThumbnail {
  [self resize:CGSizeMake(100, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.placeholder.uri = std::string(kThumbURL.UTF8String);
  }];
}

- (nullable TIFakeLoad *)loadOf:(NSString *)url {
  for (TIFakeLoad *load in _loader.loads) {
    if ([load.request.url.absoluteString isEqualToString:url]) {
      return load;
    }
  }
  return nil;
}

- (void)testAnImagePlaceholderShowsWhileTheImageLoads {
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];
  XCTAssertNotNil(thumb, @"the placeholder loads beside the image");
  XCTAssertNotNil([self loadOf:kURL]);

  [thumb succeedWithPixels:CGSizeMake(10, 10)];

  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, CGSizeMake(10, 10)));

  [[self loadOf:kURL] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];

  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, [self pixels:CGSizeMake(100, 100)]));
}

- (void)testAPlaceholderThatArrivesLateIsNotShownOverTheImage {
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];
  [[self loadOf:kURL] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];

  // The image cancelled it; a loader that called back anyway must not win.
  XCTAssertTrue(thumb.cancelled, @"no longer needed");
  [thumb deliverDespiteCancelWithPixels:CGSizeMake(10, 10)];

  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, [self pixels:CGSizeMake(100, 100)]));
}

// A placeholder nobody will see must not keep a connection from the rows on
// screen (RFC §4.4: cancelled once something makes it moot).
- (void)testRemovingThePlaceholderCancelsItsLoad {
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];

  [self setProps:^(TurboImageViewProps &props) {
    props.placeholder.uri = "";
  }];

  XCTAssertTrue(thumb.cancelled, @"nothing would show it");
}

- (void)testAHashPlaceholderCancelsTheImagePlaceholderItReplaces {
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];

  [self setProps:^(TurboImageViewProps &props) {
    props.placeholder.uri = "";
    props.placeholder.blurhash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj";
  }];

  XCTAssertTrue(thumb.cancelled, @"the hash replaced it");
}

- (void)testAFailedImageCancelsThePlaceholderItWouldNotKeep {
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];

  [[self loadOf:kURL] failWithCode:TIImageLoadErrorDecode];

  XCTAssertTrue(thumb.cancelled, @"a failure shows no placeholder by default");
}

// Only the placeholder changes, so no reload runs to re-apply it.
- (void)testANewPlaceholderUriAloneReplacesThePlaceholder {
  static NSString *const kOtherThumbURL = @"https://images.example.com/photos/harbour-thumb-2.jpg";
  [self setSourceWithThumbnail];
  TIFakeLoad *first = [self loadOf:kThumbURL];

  [self setProps:^(TurboImageViewProps &props) {
    props.placeholder.uri = std::string(kOtherThumbURL.UTF8String);
  }];

  XCTAssertTrue(first.cancelled, @"the old placeholder is no longer wanted");
  TIFakeLoad *second = [self loadOf:kOtherThumbURL];
  XCTAssertNotNil(second, @"the new placeholder loads");
  XCTAssertEqual(_loader.loads.count, 3u, @"the image's own load is not restarted");
  [second succeedWithPixels:CGSizeMake(12, 12)];
  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, CGSizeMake(12, 12)));
}

- (void)testANewPlaceholderThatFailsToLoadTakesTheOldOneOff {
  static NSString *const kMissingThumbURL = @"https://images.example.com/photos/missing-thumb.jpg";
  [self setSourceWithThumbnail];
  [[self loadOf:kThumbURL] succeedWithPixels:CGSizeMake(10, 10)];

  [self setProps:^(TurboImageViewProps &props) {
    props.placeholder.uri = std::string(kMissingThumbURL.UTF8String);
  }];
  [[self loadOf:kMissingThumbURL] fail];

  XCTAssertNil([self imageOnScreen], @"the old placeholder is not the new one");
}

- (void)testANewPlaceholderWithAnUnusableUriTakesTheOldOneOff {
  [self setSourceWithThumbnail];
  [[self loadOf:kThumbURL] succeedWithPixels:CGSizeMake(10, 10)];

  [self setProps:^(TurboImageViewProps &props) {
    props.placeholder.uri = "ftp://images.example.com/thumb.jpg";
  }];

  XCTAssertNil([self imageOnScreen]);
}

// Only `showPlaceholderOnFailure` changes, after the failure: no reload runs.
- (void)testTurningOffShowPlaceholderOnFailureClearsTheKeptPlaceholder {
  [self resize:CGSizeMake(100, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.placeholder.uri = std::string(kThumbURL.UTF8String);
    props.showPlaceholderOnFailure = true;
  }];
  [[self loadOf:kThumbURL] succeedWithPixels:CGSizeMake(10, 10)];
  [[self loadOf:kURL] failWithCode:TIImageLoadErrorDecode];
  XCTAssertNotNil([self imageOnScreen], @"kept over the failure");

  [self setProps:^(TurboImageViewProps &props) {
    props.showPlaceholderOnFailure = false;
  }];

  XCTAssertNil([self imageOnScreen]);
}

- (void)testTurningOnShowPlaceholderOnFailureShowsThePlaceholderOverTheFailure {
  [self setSourceWithThumbnail];
  [[self loadOf:kURL] failWithCode:TIImageLoadErrorDecode];
  XCTAssertNil([self imageOnScreen]);
  const NSUInteger loadsBefore = _loader.loads.count;

  [self setProps:^(TurboImageViewProps &props) {
    props.showPlaceholderOnFailure = true;
  }];

  XCTAssertEqual(_loader.loads.count, loadsBefore + 1, @"only the placeholder loads again");
  [_loader.loads.lastObject succeedWithPixels:CGSizeMake(10, 10)];
  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, CGSizeMake(10, 10)));
}

- (void)testShowPlaceholderOnFailureMidLoadLeavesThePlaceholderLoadAlone {
  // The flag only decides what a failure shows; nothing to redo yet.
  [self setSourceWithThumbnail];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];
  const NSUInteger loadsBefore = _loader.loads.count;

  [self setProps:^(TurboImageViewProps &props) {
    props.showPlaceholderOnFailure = true;
  }];

  XCTAssertEqual(_loader.loads.count, loadsBefore, @"no second placeholder load");
  XCTAssertFalse(thumb.cancelled);
  [thumb succeedWithPixels:CGSizeMake(10, 10)];
  XCTAssertTrue(CGSizeEqualToSize([self imageOnScreen].size, CGSizeMake(10, 10)));
}

- (void)testAnImagePlaceholderOnAnotherOriginGetsNoHeaders {
  // The source's credentials must not reach another origin. A port makes
  // one here, since the fake loader records only `kTestHost`'s loads.
  static NSString *const kOtherOriginThumbURL =
      @"https://images.example.com:8443/photos/harbour-thumb.jpg";
  [self resize:CGSizeMake(100, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.source.headers = {{.name = "Authorization", .value = "Bearer t0ken"}};
    props.placeholder.uri = std::string(kOtherOriginThumbURL.UTF8String);
  }];

  TIFakeLoad *thumb = [self loadOf:kOtherOriginThumbURL];
  XCTAssertNotNil(thumb);
  XCTAssertEqual(thumb.request.headers.count, 0u);
  XCTAssertEqual([self loadOf:kURL].request.headers.count, 1u, @"the source keeps its headers");
}

- (void)testAnImagePlaceholderUsesTheSourcesHeadersAndNoProcessing {
  [self resize:CGSizeMake(100, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.source.headers = {{.name = "Authorization", .value = "Bearer t0ken"}};
    props.blur = 8;
    props.placeholder.uri = std::string(kThumbURL.UTF8String);
  }];

  TIImageRequest *thumb = [self loadOf:kThumbURL].request;
  XCTAssertEqualObjects(thumb.headers, (@[ @[ @"Authorization", @"Bearer t0ken" ] ]));
  XCTAssertEqualObjects(thumb.processorKey, @"");
  XCTAssertNotEqualObjects([self loadOf:kURL].request.processorKey, @"");
}

#pragma mark Prefetching

/// A prefetch stores the original on disk, under the view's key.
- (void)testAPrefetchStoresTheOriginalOnDiskUnderTheViewsKey {
  id module = [NSClassFromString(@"TurboImageModule") new];
  [module prefetch:@[ @{@"uri" : kURL} ]
       cachePolicy:@"default"
           resolve:^(id) {
           }
            reject:^(NSString *, NSString *, NSError *){
            }];
  XCTAssertEqual(_loader.prefetches.count, 1u);
  TIImageRequest *prefetched = _loader.prefetches[0];

  [self resize:CGSizeMake(300, 80)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.blur = 4;
  }];
  TIImageRequest *shown = _loader.loads[0].request;

  XCTAssertEqualObjects(prefetched.cacheKey, shown.cacheKey);
  XCTAssertTrue(prefetched.diskCacheWrite);
  XCTAssertFalse(prefetched.memoryCacheWrite, @"nothing is decoded");
  XCTAssertEqualObjects(prefetched.processorKey, @"");
  XCTAssertTrue(CGSizeEqualToSize(prefetched.decodeSize, CGSizeZero));
}

/// An empty list has nothing to wait for (1.x #396 never settled it on Android).
- (void)testPrefetchingAnEmptyListResolvesTrue {
  id module = [NSClassFromString(@"TurboImageModule") new];
  __block id result = nil;
  [module prefetch:@[]
      cachePolicy:@"default"
      resolve:^(id value) {
        result = value;
      }
      reject:^(NSString *, NSString *, NSError *) {
        XCTFail(@"rejected");
      }];
  XCTAssertEqualObjects(result, @YES);
}

/// Two prefetches in flight at once each settle with their own result, in
/// whatever order their loads finish (1.x #425 left the first unsettled).
- (void)testOverlappingPrefetchesSettleIndependently {
  id module = [NSClassFromString(@"TurboImageModule") new];
  __block id first = nil;
  __block id second = nil;
  void (^noReject)(NSString *, NSString *, NSError *) = ^(NSString *, NSString *, NSError *) {
    XCTFail(@"rejected");
  };
  [module prefetch:@[ @{@"uri" : kURL}, @{@"uri" : kThumbURL} ]
       cachePolicy:@"default"
           resolve:^(id value) {
             first = value;
           }
            reject:noReject];
  [module prefetch:@[ @{@"uri" : kURL} ]
       cachePolicy:@"default"
           resolve:^(id value) {
             second = value;
           }
            reject:noReject];
  XCTAssertEqual(_loader.prefetchCompletions.count, 3u);

  // The second call's only load finishes first, while the first's are pending.
  _loader.prefetchCompletions[2](YES);
  XCTAssertEqualObjects(second, @YES);
  XCTAssertNil(first);

  _loader.prefetchCompletions[0](NO);
  XCTAssertNil(first, @"one of its loads is still pending");
  _loader.prefetchCompletions[1](YES);
  XCTAssertEqualObjects(first, @NO);
  XCTAssertEqualObjects(second, @YES, @"the first call's failure is not the second's");
}

#pragma mark contentPosition and own-size modes

- (nullable UIImageView *)imageView {
  NSMutableArray<UIView *> *views = [_view.subviews mutableCopy];
  while (views.count > 0) {
    UIView *view = views.firstObject;
    [views removeObjectAtIndex:0];
    if ([view isKindOfClass:UIImageView.class]) {
      return (UIImageView *)view;
    }
    [views addObjectsFromArray:view.subviews];
  }
  return nil;
}

- (void)testAPositionedCoverDrawsInTheCoresRectangle {
  [self resize:CGSizeMake(200, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.resizeMode = TurboImageViewResizeMode::Cover;
    props.contentPositionY = 1;  // bottom
  }];

  // 50x50 covering 200x100: 200x200, its bottom 100 shown.
  [_loader.loads[0] succeedWithPixels:CGSizeMake(50, 50)];

  XCTAssertTrue(CGRectEqualToRect([self imageView].frame, CGRectMake(0, -100, 200, 200)));
}

- (void)testCenterDrawsABitmapAtItsPixelsOverTheScreenScale {
  // 150 px drawn as 150 px (like Android), not 150 points.
  [self resize:CGSizeMake(200, 100)];
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(kURL.UTF8String);
    props.resizeMode = TurboImageViewResizeMode::Center;
  }];

  [_loader.loads[0] succeedWithPixels:CGSizeMake(150, 150)];

  const CGFloat side = 150 / _scale;
  XCTAssertTrue(CGRectEqualToRect([self imageView].frame,
                                  CGRectMake((200 - side) / 2, (100 - side) / 2, side, side)));
}

#pragma mark Invalidation

// RN invalidates instead of recycling when its pool is full (1024 views),
// and when a surface stops: the view must stop its work, not let it run on.
- (void)testInvalidatingTheViewCancelsItsLoads {
  [self setSourceWithThumbnail];
  TIFakeLoad *image = [self loadOf:kURL];
  TIFakeLoad *thumb = [self loadOf:kThumbURL];

  [_view invalidate];

  XCTAssertTrue(image.cancelled);
  XCTAssertTrue(thumb.cancelled);
}

- (void)testAnInvalidatedViewNeverRetries {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];

  [_view invalidate];
  [self enterBackground];
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 1u);
}

#pragma mark Retry after a network failure

- (void)testANetworkFailureRetriesWhenTheAppReturns {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];

  [self enterBackground];
  XCTAssertEqual(_loader.loads.count, 1u, @"nothing retries in the background");
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 2u);
  XCTAssertEqualObjects(_loader.loads[1].request.url, _loader.loads[0].request.url);
  [_loader.loads[1] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];
  XCTAssertNotNil([self imageOnScreen]);
}

- (void)testANetworkFailureRetriesWhenTheNetworkReturns {
  // Offline in the foreground: no trip to the background is coming.
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];

  [self networkReturns];

  XCTAssertEqual(_loader.loads.count, 2u);
  [_loader.loads[1] succeedWithPixels:[self pixels:CGSizeMake(100, 100)]];
  XCTAssertNotNil([self imageOnScreen]);
}

- (void)testTheNetworkReturningInTheBackgroundLeavesTheRetryToTheForeground {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];
  [self enterBackground];

  [self networkReturns];
  XCTAssertEqual(_loader.loads.count, 1u, @"nothing loads in the background");
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 2u);
}

- (void)testOtherFailuresAreNotRetried {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] failWithCode:TIImageLoadErrorDecode];

  [self enterBackground];
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testAMissingLocalFileIsNotRetried {
  // The adapter reports a file it cannot read as `network`; no return to
  // the app brings it back.
  // `kTestHost` as the file URL's host, so the fake loader records it.
  [self resize:CGSizeMake(100, 100)];
  [self setSource:[NSString stringWithFormat:@"file://%@/missing/photo.jpg", kTestHost]];
  [_loader.loads[0] fail];

  [self enterBackground];
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 1u);
}

- (void)testALoadCutOffByTheBackgroundRetriesAsSoonAsItFails {
  // iOS reports the dropped connection only after the app is back.
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [self enterBackground];
  [self enterForeground];
  XCTAssertEqual(_loader.loads.count, 1u, @"still in flight: nothing to retry");

  [_loader.loads[0] fail];

  XCTAssertEqual(_loader.loads.count, 2u);
}

- (void)testALoadStartedInTheBackgroundRetriesWhenCutOffAfterTheReturn {
  // The app keeps running for a few seconds after it leaves the screen, so
  // a source can arrive then; the suspension that follows cuts its load.
  [self resize:CGSizeMake(100, 100)];
  [self enterBackground];
  [self setSource:kURL];
  [self enterForeground];
  XCTAssertEqual(_loader.loads.count, 1u, @"still in flight: nothing to retry");

  [_loader.loads[0] fail];

  XCTAssertEqual(_loader.loads.count, 2u);
}

- (void)testALoadThatFailsInTheBackgroundWaitsForTheForeground {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [self enterBackground];
  [_loader.loads[0] fail];
  XCTAssertEqual(_loader.loads.count, 1u);

  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 2u);
}

- (void)testAFailedRetryWaitsForTheNextReturn {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];
  [self enterBackground];
  [self enterForeground];

  [_loader.loads[1] fail];
  XCTAssertEqual(_loader.loads.count, 2u, @"no retry loop");

  [self enterBackground];
  [self enterForeground];
  XCTAssertEqual(_loader.loads.count, 3u);
}

- (void)testANewSourceForgetsTheFailure {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  [_loader.loads[0] fail];
  [self setSource:kThumbURL];
  [_loader.loads[1] failWithCode:TIImageLoadErrorDecode];

  [self enterBackground];
  [self enterForeground];

  XCTAssertEqual(_loader.loads.count, 2u);
}

#pragma mark Helpers

- (void)enterBackground {
  [NSNotificationCenter.defaultCenter
      postNotificationName:UIApplicationDidEnterBackgroundNotification
                    object:nil];
}

/// What the view's network monitor posts when a lost path comes back.
- (void)networkReturns {
  [NSNotificationCenter.defaultCenter postNotificationName:@"TurboImageNetworkDidReturn"
                                                    object:nil];
}

- (void)enterForeground {
  [NSNotificationCenter.defaultCenter
      postNotificationName:UIApplicationWillEnterForegroundNotification
                    object:nil];
}

/// A 100×100 pt view showing its image, decoded for that size.
- (void)showLoadedImage {
  [self showLoadedImageOfPixels:[self pixels:CGSizeMake(100, 100)]];
}

- (void)showLoadedImageOfPixels:(CGSize)pixels {
  [self resize:CGSizeMake(100, 100)];
  [self setSource:kURL];
  XCTAssertEqual(_loader.loads.count, 1u);
  [_loader.loads[0] succeedWithPixels:pixels];
}

- (CGSize)pixels:(CGSize)points {
  return CGSizeMake(points.width * _scale, points.height * _scale);
}

/// A props transaction in Fabric's order: props, frame, finalizeUpdates.
- (void)setProps:(void (^)(TurboImageViewProps &props))change {
  auto next = std::make_shared<TurboImageViewProps>(_props ? *_props : TurboImageViewProps{});
  change(*next);
  [_view updateProps:next oldProps:_props];
  _props = next;
  [_view finalizeUpdates:RNComponentViewUpdateMaskProps];
}

- (void)setSource:(NSString *)uri {
  [self setProps:^(TurboImageViewProps &props) {
    props.source.uri = std::string(uri.UTF8String);
  }];
}

/// What Fabric does when layout gives the view a new frame.
- (void)resize:(CGSize)size {
  [self resize:size contentInset:0];
}

/// `inset` on every edge: what a border or padding makes of the frame.
- (void)resize:(CGSize)size contentInset:(CGFloat)inset {
  LayoutMetrics next = _layout;
  next.frame.size = {size.width, size.height};
  next.contentInsets = {inset, inset, inset, inset};
  next.displayType = DisplayType::Flex;
  [_view updateLayoutMetrics:next oldLayoutMetrics:_layout];
  _layout = next;
  [_view finalizeUpdates:RNComponentViewUpdateMaskLayoutMetrics];
}

// The image view sits inside the content view's clipping container.
- (nullable UIImage *)imageOnScreen {
  NSMutableArray<UIView *> *views = [_view.subviews mutableCopy];
  while (views.count > 0) {
    UIView *view = views.firstObject;
    [views removeObjectAtIndex:0];
    if ([view isKindOfClass:UIImageView.class]) {
      return ((UIImageView *)view).image;
    }
    [views addObjectsFromArray:view.subviews];
  }
  return nil;
}

@end
