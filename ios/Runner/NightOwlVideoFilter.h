#import <CoreImage/CoreImage.h>
#import <Flutter/Flutter.h>
#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/VideoProcessingAdapter.h>

NS_ASSUME_NONNULL_BEGIN

/// One camera filter for a video call, applied to every frame before it is
/// shown in the own-picture preview and sent to the other person.
///
/// Runs on the camera's capture thread; `filter` is set from the main
/// thread. Anything that cannot be filtered (an unknown name, a frame that is
/// not a pixel buffer, no memory for the result) is passed on unchanged, so a
/// filter can never take the picture away.
@interface NightOwlFilterProcessor : NSObject <ExternalVideoProcessingDelegate>

/// The names `filter` accepts: glam, warm, cool, vivid, film, mono.
@property(class, nonatomic, readonly) NSArray<NSString *> *names;

/// The filter in use; nil or an unknown name leaves frames as they are.
@property(atomic, copy, nullable) NSString *filter;

/// The look itself, on one picture. Returns nil for an unknown name.
+ (nullable CIImage *)image:(CIImage *)image withFilter:(NSString *)name;

@end

/// Channel "night_owl/video_filter": Dart names the camera track of the call
/// and the filter to put on it ("set" {trackId, filter}; an empty filter
/// takes it off). Answers whether the track was found.
@interface NightOwlVideoFilter : NSObject <FlutterPlugin>
@end

NS_ASSUME_NONNULL_END
