#import "NightOwlVideoFilter.h"

#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>

/// Brightness, contrast and saturation in one step.
static CIImage *Tone(CIImage *image, double saturation, double brightness, double contrast) {
  return [image imageByApplyingFilter:@"CIColorControls"
                  withInputParameters:@{
                    kCIInputSaturationKey : @(saturation),
                    kCIInputBrightnessKey : @(brightness),
                    kCIInputContrastKey : @(contrast),
                  }];
}

/// Scales the red, green and blue of every pixel (warmer or cooler light).
static CIImage *Balance(CIImage *image, double red, double green, double blue) {
  return [image imageByApplyingFilter:@"CIColorMatrix"
                  withInputParameters:@{
                    @"inputRVector" : [CIVector vectorWithX:red Y:0 Z:0 W:0],
                    @"inputGVector" : [CIVector vectorWithX:0 Y:green Z:0 W:0],
                    @"inputBVector" : [CIVector vectorWithX:0 Y:0 Z:blue W:0],
                  }];
}

/// Soft glam: skin and light are softened by mixing a blurred copy into the
/// picture, bright areas get a little glow, and the tone is a touch warmer
/// and brighter. No face detection: it is a soft-focus look for the whole
/// picture, cheap enough for every frame of a call.
static CIImage *Glam(CIImage *image) {
  CGRect extent = image.extent;
  CIImage *blurred = [[[image imageByClampingToExtent]
      imageByApplyingFilter:@"CIGaussianBlur"
        withInputParameters:@{kCIInputRadiusKey : @(5.0)}] imageByCroppingToRect:extent];
  // 40 % of the blurred copy over the sharp picture.
  CIImage *veil = [blurred imageByApplyingFilter:@"CIColorMatrix"
                             withInputParameters:@{
                               @"inputAVector" : [CIVector vectorWithX:0 Y:0 Z:0 W:0.4],
                             }];
  CIImage *soft = [veil imageByCompositingOverImage:image];
  CIImage *glow = [[[soft imageByClampingToExtent]
      imageByApplyingFilter:@"CIBloom"
        withInputParameters:@{kCIInputRadiusKey : @(8.0), kCIInputIntensityKey : @(0.3)}]
      imageByCroppingToRect:extent];
  return Balance(Tone(glow, 1.06, 0.02, 1.02), 1.04, 1.0, 0.96);
}

@implementation NightOwlFilterProcessor {
  CIContext *_context;
  CVPixelBufferPoolRef _pool;
  size_t _poolWidth, _poolHeight;
  OSType _poolFormat;
}

+ (NSArray<NSString *> *)names {
  return @[ @"glam", @"warm", @"cool", @"vivid", @"film", @"mono" ];
}

+ (CIImage *)image:(CIImage *)image withFilter:(NSString *)name {
  if ([name isEqualToString:@"glam"]) return Glam(image);
  if ([name isEqualToString:@"warm"]) return Balance(Tone(image, 1.1, 0.0, 1.0), 1.07, 1.01, 0.92);
  if ([name isEqualToString:@"cool"]) return Balance(Tone(image, 1.05, 0.0, 1.0), 0.93, 1.0, 1.07);
  if ([name isEqualToString:@"vivid"]) return Tone(image, 1.35, 0.0, 1.08);
  if ([name isEqualToString:@"film"]) {
    return [[image imageByApplyingFilter:@"CIPhotoEffectInstant" withInputParameters:@{}]
        imageByCroppingToRect:image.extent];
  }
  if ([name isEqualToString:@"mono"]) return Tone(image, 0.0, 0.0, 1.1);
  return nil;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _context = [CIContext contextWithOptions:@{kCIContextCacheIntermediates : @NO}];
  }
  return self;
}

- (void)dealloc {
  if (_pool) CVPixelBufferPoolRelease(_pool);
}

/// A buffer of the same size and pixel format as [input], from a pool that
/// is rebuilt when the camera changes its format.
- (CVPixelBufferRef)newBufferLike:(CVPixelBufferRef)input CF_RETURNS_RETAINED {
  size_t width = CVPixelBufferGetWidth(input), height = CVPixelBufferGetHeight(input);
  OSType format = CVPixelBufferGetPixelFormatType(input);
  if (!_pool || width != _poolWidth || height != _poolHeight || format != _poolFormat) {
    if (_pool) CVPixelBufferPoolRelease(_pool);
    _pool = NULL;
    NSDictionary *attributes = @{
      (id)kCVPixelBufferPixelFormatTypeKey : @(format),
      (id)kCVPixelBufferWidthKey : @(width),
      (id)kCVPixelBufferHeightKey : @(height),
      (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    if (CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attributes,
                                &_pool) != kCVReturnSuccess) {
      _pool = NULL;
      return NULL;
    }
    _poolWidth = width;
    _poolHeight = height;
    _poolFormat = format;
  }
  CVPixelBufferRef output = NULL;
  if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &output) != kCVReturnSuccess) {
    return NULL;
  }
  return output;
}

- (RTC_OBJC_TYPE(RTCVideoFrame) *)onFrame:(RTC_OBJC_TYPE(RTCVideoFrame) *)frame {
  NSString *name = self.filter;
  if (name.length == 0 || ![frame.buffer isKindOfClass:[RTC_OBJC_TYPE(RTCCVPixelBuffer) class]]) {
    return frame;
  }
  RTC_OBJC_TYPE(RTCCVPixelBuffer) *source = (RTC_OBJC_TYPE(RTCCVPixelBuffer) *)frame.buffer;
  CVPixelBufferRef input = source.pixelBuffer;
  CIImage *image = [CIImage imageWithCVPixelBuffer:input];
  CIImage *filtered = image ? [NightOwlFilterProcessor image:image withFilter:name] : nil;
  if (!filtered) return frame;
  CVPixelBufferRef output = [self newBufferLike:input];
  if (!output) return frame;
  // Same colour description as the camera's buffer, so nothing shifts.
  CVBufferPropagateAttachments(input, output);
  [_context render:filtered toCVPixelBuffer:output];
  // The camera's crop and scale request is kept as it was.
  RTC_OBJC_TYPE(RTCCVPixelBuffer) *buffer =
      [[RTC_OBJC_TYPE(RTCCVPixelBuffer) alloc] initWithPixelBuffer:output
                                                      adaptedWidth:source.width
                                                     adaptedHeight:source.height
                                                         cropWidth:source.cropWidth
                                                        cropHeight:source.cropHeight
                                                             cropX:source.cropX
                                                             cropY:source.cropY];
  CVPixelBufferRelease(output);
  return [[RTC_OBJC_TYPE(RTCVideoFrame) alloc] initWithBuffer:buffer
                                                     rotation:frame.rotation
                                                  timeStampNs:frame.timeStampNs];
}

@end

/// Tells once that a camera track has given a picture. Changes nothing in it.
@interface NightOwlFrameWaiter : NSObject <ExternalVideoProcessingDelegate>
/// Called on the main thread, once: whether a picture came.
@property(nonatomic, copy) void (^done)(BOOL came);
@end

@implementation NightOwlFrameWaiter

- (void)finish:(BOOL)came {
  dispatch_async(dispatch_get_main_queue(), ^{
    void (^done)(BOOL) = self.done;
    self.done = nil;
    if (done) done(came);
  });
}

- (RTC_OBJC_TYPE(RTCVideoFrame) *)onFrame:(RTC_OBJC_TYPE(RTCVideoFrame) *)frame {
  [self finish:YES];
  return frame;
}

@end

@implementation NightOwlVideoFilter {
  /// The filter of each camera track, by track id. Main thread only.
  NSMutableDictionary<NSString *, NightOwlFilterProcessor *> *_processors;
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  FlutterMethodChannel *channel =
      [FlutterMethodChannel methodChannelWithName:@"night_owl/video_filter"
                                  binaryMessenger:[registrar messenger]];
  [registrar addMethodCallDelegate:[[NightOwlVideoFilter alloc] init] channel:channel];
}

- (instancetype)init {
  self = [super init];
  if (self) _processors = [NSMutableDictionary new];
  return self;
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : nil;
  NSString *trackId = [args[@"trackId"] isKindOfClass:[NSString class]] ? args[@"trackId"] : nil;
  NSString *filter = [args[@"filter"] isKindOfClass:[NSString class]] ? args[@"filter"] : @"";
  BOOL wait = [call.method isEqualToString:@"nextFrame"];
  if (!(wait || [call.method isEqualToString:@"set"]) || trackId.length == 0) {
    result(FlutterMethodNotImplemented);
    return;
  }
  NSDictionary<NSString *, id<LocalTrack>> *tracks =
      FlutterWebRTCPlugin.sharedSingleton.localTracks ?: @{};
  // Tracks that are gone (camera turned off, flipped, call over) take their
  // filters with them.
  for (NSString *known in _processors.allKeys) {
    if (!tracks[known]) [_processors removeObjectForKey:known];
  }
  id<LocalTrack> found = tracks[trackId];
  if (![found isKindOfClass:[LocalVideoTrack class]]) {
    result(@NO);
    return;
  }
  LocalVideoTrack *track = (LocalVideoTrack *)found;
  if (wait) {
    NightOwlFrameWaiter *waiter = [[NightOwlFrameWaiter alloc] init];
    __weak NightOwlFrameWaiter *weakWaiter = waiter;
    waiter.done = ^(BOOL came) {
      // On the main thread: the capture thread is going through the list of
      // processors while it calls them.
      if (weakWaiter) [track removeProcessing:weakWaiter];
      result(@YES);
    };
    [track addProcessing:waiter];
    // The camera may give no picture (another app took it): 1 s at most.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [waiter finish:NO];
    });
    return;
  }
  NightOwlFilterProcessor *processor = _processors[trackId];
  BOOL known = [NightOwlFilterProcessor.names containsObject:filter];
  if (!known) {
    if (processor) {
      [track removeProcessing:processor];
      [_processors removeObjectForKey:trackId];
    }
    result(@YES);
    return;
  }
  if (!processor) {
    processor = [[NightOwlFilterProcessor alloc] init];
    _processors[trackId] = processor;
    [track addProcessing:processor];
  }
  processor.filter = filter;
  result(@YES);
}

@end
