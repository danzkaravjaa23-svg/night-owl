// The camera filters of a video call (Runner/NightOwlVideoFilter.m), run on
// frames shaped like the camera's: NV12 pixel buffers of one colour, so the
// effect of each filter can be read back as numbers.
//
// Classes are looked up by name: the test bundle does not link WebRTC or the
// app itself, it runs inside the app.

#import <CoreVideo/CoreVideo.h>
#import <XCTest/XCTest.h>

#import "../Runner/NightOwlVideoFilter.h"

static const size_t kWidth = 320, kHeight = 240;
static const int64_t kTime = 123456789;

typedef struct {
  double luma, blue, red;  // Y, Cb, Cr
} Colour;

/// A camera-like buffer filled with one colour.
static CVPixelBufferRef MakeBuffer(Colour colour) CF_RETURNS_RETAINED {
  CVPixelBufferRef buffer = NULL;
  NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
  CVPixelBufferCreate(kCFAllocatorDefault, kWidth, kHeight,
                      kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                      (__bridge CFDictionaryRef)attributes, &buffer);
  CVPixelBufferLockBaseAddress(buffer, 0);
  uint8_t *y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0);
  size_t yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0);
  for (size_t row = 0; row < kHeight; row++) memset(y + row * yStride, (int)colour.luma, kWidth);
  uint8_t *uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1);
  size_t uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
  for (size_t row = 0; row < kHeight / 2; row++) {
    for (size_t col = 0; col < kWidth / 2; col++) {
      uv[row * uvStride + 2 * col] = (uint8_t)colour.blue;
      uv[row * uvStride + 2 * col + 1] = (uint8_t)colour.red;
    }
  }
  CVPixelBufferUnlockBaseAddress(buffer, 0);
  // Like the camera, the buffer says how its colours are to be read.
  CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                        kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
  CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                        kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
  CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                        kCVImageBufferTransferFunction_ITU_R_709_2,
                        kCVAttachmentMode_ShouldPropagate);
  return buffer;
}

/// The average colour of the middle of [buffer] (edges can be softened).
static Colour MeanOf(CVPixelBufferRef buffer) {
  CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
  const uint8_t *y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0);
  size_t yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0);
  const uint8_t *uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1);
  size_t uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
  double luma = 0, blue = 0, red = 0;
  size_t count = 0;
  for (size_t row = kHeight / 4; row < 3 * kHeight / 4; row += 2) {
    for (size_t col = kWidth / 4; col < 3 * kWidth / 4; col += 2) {
      luma += y[row * yStride + col];
      blue += uv[(row / 2) * uvStride + 2 * (col / 2)];
      red += uv[(row / 2) * uvStride + 2 * (col / 2) + 1];
      count++;
    }
  }
  CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
  return (Colour){luma / count, blue / count, red / count};
}

@interface NightOwlVideoFilterTests : XCTestCase
@end

@implementation NightOwlVideoFilterTests

- (NightOwlFilterProcessor *)processorWith:(NSString *)filter {
  NightOwlFilterProcessor *processor =
      [[NSClassFromString(@"NightOwlFilterProcessor") alloc] init];
  XCTAssertNotNil(processor);
  processor.filter = filter;
  return processor;
}

- (RTCVideoFrame *)frameOf:(Colour)colour {
  CVPixelBufferRef pixels = MakeBuffer(colour);
  RTCCVPixelBuffer *buffer =
      [[NSClassFromString(@"RTCCVPixelBuffer") alloc] initWithPixelBuffer:pixels];
  CVPixelBufferRelease(pixels);
  return [[NSClassFromString(@"RTCVideoFrame") alloc] initWithBuffer:buffer
                                                             rotation:RTCVideoRotation_90
                                                          timeStampNs:kTime];
}

/// What [filter] makes of a picture of one colour.
- (Colour)colour:(Colour)colour through:(NSString *)filter {
  RTCVideoFrame *result = [[self processorWith:filter] onFrame:[self frameOf:colour]];
  return MeanOf(((RTCCVPixelBuffer *)result.buffer).pixelBuffer);
}

- (void)testWithoutAFilterTheFrameIsPassedOnUntouched {
  RTCVideoFrame *frame = [self frameOf:(Colour){120, 100, 160}];
  XCTAssertTrue([[self processorWith:nil] onFrame:frame] == frame);
  XCTAssertTrue([[self processorWith:@""] onFrame:frame] == frame);
  XCTAssertTrue([[self processorWith:@"sparkle"] onFrame:frame] == frame);
}

- (void)testEveryFilterGivesANewFrameOfTheSameShape {
  NSArray<NSString *> *names = [NSClassFromString(@"NightOwlFilterProcessor") names];
  XCTAssertEqualObjects(names, (@[ @"glam", @"warm", @"cool", @"vivid", @"film", @"mono" ]));
  for (NSString *name in names) {
    RTCVideoFrame *frame = [self frameOf:(Colour){120, 100, 160}];
    CVPixelBufferRef input = ((RTCCVPixelBuffer *)frame.buffer).pixelBuffer;
    RTCVideoFrame *result = [[self processorWith:name] onFrame:frame];
    XCTAssertTrue(result != frame, @"%@", name);
    XCTAssertEqual(result.rotation, RTCVideoRotation_90, @"%@", name);
    XCTAssertEqual(result.timeStampNs, kTime, @"%@", name);
    XCTAssertEqual(result.width, (int)kWidth, @"%@", name);
    XCTAssertEqual(result.height, (int)kHeight, @"%@", name);
    XCTAssertTrue([result.buffer isKindOfClass:NSClassFromString(@"RTCCVPixelBuffer")], @"%@", name);
    CVPixelBufferRef output = ((RTCCVPixelBuffer *)result.buffer).pixelBuffer;
    XCTAssertTrue(output != input, @"%@: the camera's own buffer must not be changed", name);
    XCTAssertEqual(CVPixelBufferGetWidth(output), kWidth, @"%@", name);
    XCTAssertEqual(CVPixelBufferGetHeight(output), kHeight, @"%@", name);
    XCTAssertEqual(CVPixelBufferGetPixelFormatType(output),
                   CVPixelBufferGetPixelFormatType(input), @"%@", name);
    // The camera's buffer still holds the picture it had.
    Colour kept = MeanOf(input);
    XCTAssertEqualWithAccuracy(kept.luma, 120, 0.5, @"%@", name);
    XCTAssertEqualWithAccuracy(kept.blue, 100, 0.5, @"%@", name);
    XCTAssertEqualWithAccuracy(kept.red, 160, 0.5, @"%@", name);
  }
}

- (void)testManyFramesInARowKeepWorking {
  NightOwlFilterProcessor *processor = [self processorWith:@"glam"];
  for (int i = 0; i < 60; i++) {
    @autoreleasepool {
      RTCVideoFrame *frame = [self frameOf:(Colour){120, 128, 128}];
      XCTAssertTrue([processor onFrame:frame] != frame, @"frame %d", i);
    }
  }
}

- (void)testMonoTakesTheColourOut {
  Colour result = [self colour:(Colour){120, 90, 170} through:@"mono"];
  XCTAssertEqualWithAccuracy(result.blue, 128, 4);
  XCTAssertEqualWithAccuracy(result.red, 128, 4);
}

- (void)testWarmIsRedderAndCoolIsBluer {
  Colour grey = {128, 128, 128};
  Colour warm = [self colour:grey through:@"warm"];
  XCTAssertGreaterThan(warm.red, 129.5);
  XCTAssertLessThan(warm.blue, 126.5);
  Colour cool = [self colour:grey through:@"cool"];
  XCTAssertLessThan(cool.red, 126.5);
  XCTAssertGreaterThan(cool.blue, 129.5);
}

- (void)testVividMakesColoursStronger {
  Colour before = {120, 100, 160};
  Colour after = [self colour:before through:@"vivid"];
  XCTAssertLessThan(after.blue, before.blue - 2);
  XCTAssertGreaterThan(after.red, before.red + 2);
}

- (void)testFilmChangesThePicture {
  Colour before = {120, 100, 160};
  Colour after = [self colour:before through:@"film"];
  double change = fabs(after.luma - before.luma) + fabs(after.blue - before.blue) +
                  fabs(after.red - before.red);
  XCTAssertGreaterThan(change, 3);
}

- (void)testSoftGlamKeepsAPlainPictureCloseToItself {
  // Soft glam softens, glows a little and warms a little: a flat grey
  // picture must stay a slightly brighter, slightly warmer grey, not turn
  // dark, white or coloured.
  Colour result = [self colour:(Colour){128, 128, 128} through:@"glam"];
  XCTAssertGreaterThan(result.luma, 124);
  XCTAssertLessThan(result.luma, 175);
  XCTAssertEqualWithAccuracy(result.blue, 128, 10);
  XCTAssertEqualWithAccuracy(result.red, 128, 10);
  XCTAssertGreaterThanOrEqual(result.red, result.blue);
}

@end
