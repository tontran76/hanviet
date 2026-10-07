//
//  HandwrittenEngineWrapper.mm
//  hanviet
//
//  Layer 2 — Objective-C++ bridge between Swift (UIImage / NSString) and the
//  Layer 3 C++ engine (HandwrittenEngine + NCNN + preprocess.c).
//
//  Latency contract reported in PredictionResult (all milliseconds):
//    latencyMs    = raster (UIImage -> gray) + preprocessMs + inferenceMs
//    preprocessMs = hccr_preprocess() from the repo's shared preprocess.c
//    inferenceMs  = ncnn forward + softmax + top-k
//

#import "HandwrittenEngineWrapper.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>

#include "HandwrittenEngine.hpp"

NS_ASSUME_NONNULL_BEGIN

static const int kDefaultTopK = 5;

#pragma mark - PredictionCandidate

@implementation PredictionCandidate

- (instancetype)initWithCharacter:(NSString *)character probability:(float)probability {
    self = [super init];
    if (self) {
        _character = [character copy];
        _probability = probability;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"%@ (%.1f%%)", self.character,
                                      self.probability * 100.0f];
}

@end

#pragma mark - PredictionResult

@implementation PredictionResult

- (instancetype)initWithCandidates:(NSArray<PredictionCandidate *> *)candidates
                         latencyMs:(double)latencyMs
                       preprocessMs:(double)preprocessMs
                        inferenceMs:(double)inferenceMs
                             hasInk:(BOOL)hasInk
                            success:(BOOL)success {
    self = [super init];
    if (self) {
        _candidates = [candidates copy];
        _latencyMs = latencyMs;
        _preprocessMs = preprocessMs;
        _inferenceMs = inferenceMs;
        _hasInk = hasInk;
        _success = success;
    }
    return self;
}

- (nullable NSString *)topCharacter {
    return self.candidates.firstObject.character;
}

@end

#pragma mark - HandwrittenEngineWrapper

@implementation HandwrittenEngineWrapper {
    std::unique_ptr<hccr::HandwrittenEngine> _engine;
    NSString *_lastError;
}

// Rasterization cap: keeps UIImage -> grayscale bounded (~1 MB buffer) while
// staying far above the 64x64 model input after preprocess.c downsampling.
static const size_t kMaxRasterDimension = 1024;

/// Normalize non-`.up` orientations by re-rendering (rare: our canvas always
/// produces `.up` images, this is defensive for photo/gallery inputs).
static UIImage *HCCROrientedUp(UIImage *image) {
    if (image.imageOrientation == UIImageOrientationUp || image.CGImage == nil) {
        return image;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    UIImage *flat = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, image.size.width, image.size.height)];
    }];
    return flat;
}

/// UIImage -> row-major uint8 grayscale (255 = white paper, 0 = black stroke),
/// long edge capped at kMaxRasterDimension. Layout verified top-down, matching
/// CGImage row order — no vertical flip required.
static BOOL HCCRImageToGray(UIImage *image, std::vector<uint8_t> &out, int &w, int &h) {
    UIImage *src = HCCROrientedUp(image);
    CGImageRef cg = src.CGImage;
    if (cg == nil) return NO;

    const size_t cw = CGImageGetWidth(cg);
    const size_t ch = CGImageGetHeight(cg);
    if (cw == 0 || ch == 0) return NO;

    double scale = 1.0;
    const size_t longest = std::max(cw, ch);
    if (longest > kMaxRasterDimension) {
        scale = static_cast<double>(kMaxRasterDimension) / static_cast<double>(longest);
    }
    w = std::max(1, static_cast<int>(std::lround(static_cast<double>(cw) * scale)));
    h = std::max(1, static_cast<int>(std::lround(static_cast<double>(ch) * scale)));

    out.assign(static_cast<size_t>(w) * static_cast<size_t>(h), 255);

    CGColorSpaceRef graySpace = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(out.data(), static_cast<size_t>(w),
                                             static_cast<size_t>(h), 8,
                                             static_cast<size_t>(w), graySpace,
                                             (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(graySpace);
    if (ctx == nullptr) {
        out.clear();
        return NO;
    }

    // Opaque white backing so transparent pixels read as paper, not ink.
    CGContextSetGrayFillColor(ctx, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    // Keep aspect ratio; fill the whole raster rect (raster w/h derive from cg).
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);
    return YES;
}

static double HCCRMsSince(std::chrono::steady_clock::time_point start) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
        .count();
}

- (nullable instancetype)initWithParamPath:(NSString *)paramPath
                                   binPath:(NSString *)binPath
                             charsetPath:(NSString *)charsetPath {
    self = [super init];
    if (self == nil) return nil;

    _engine = std::make_unique<hccr::HandwrittenEngine>();
    // numThreads = 2: keeps the < 5 ms target on A-series chips without
    // starving the 60 fps main thread (drawing continues during inference).
    BOOL ok = _engine->load(paramPath.UTF8String, binPath.UTF8String,
                            charsetPath.UTF8String, /*numThreads=*/2);
    if (!ok) {
        NSString *why = [NSString stringWithUTF8String:_engine->lastError().c_str()];
        _lastError = why ?: @"engine load failed";
        NSLog(@"[HCCR] engine load failed: %@", _lastError);
        _engine.reset();
        return nil;
    }
    _lastError = @"";
    NSLog(@"[HCCR] engine ready: %zu classes", _engine->numClasses());
    return self;
}

- (BOOL)isReady {
    return _engine != nullptr && _engine->loaded();
}

- (NSString *)lastError {
    return _lastError ?: @"";
}

- (PredictionResult *)recognizeCharacterFromImage:(UIImage *)image {
    if (!self.isReady) {
        return [[PredictionResult alloc] initWithCandidates:@[]
                                                  latencyMs:0
                                                preprocessMs:0
                                                 inferenceMs:0
                                                      hasInk:NO
                                                     success:NO];
    }

    const auto t0 = std::chrono::steady_clock::now();

    // 1) UIImage -> gray uint8 raster (background queue only).
    std::vector<uint8_t> gray;
    int w = 0, h = 0;
    if (!HCCRImageToGray(image, gray, w, h)) {
        return [[PredictionResult alloc] initWithCandidates:@[]
                                                  latencyMs:0
                                                preprocessMs:0
                                                 inferenceMs:0
                                                      hasInk:NO
                                                     success:NO];
    }
    const double rasterMs = HCCRMsSince(t0);

    // 2) preprocess.c (shared C) -> 64x64, then NCNN forward + softmax + top-k.
    hccr::Prediction prediction = _engine->recognize(gray.data(), w, h, kDefaultTopK);

    // 3) Marshal candidates into ObjC for Swift.
    NSMutableArray<PredictionCandidate *> *candidates =
        [NSMutableArray arrayWithCapacity:prediction.candidates.size()];
    for (const hccr::Candidate &c : prediction.candidates) {
        NSString *ch = [NSString stringWithUTF8String:c.character.c_str()] ?: @"?";
        [candidates addObject:[[PredictionCandidate alloc] initWithCharacter:ch
                                                                probability:c.probability]];
    }

    const double latencyMs =
        rasterMs + prediction.timing.preprocessMs + prediction.timing.inferenceMs;

    if (!prediction.ok) {
        _lastError = [NSString stringWithUTF8String:_engine->lastError().c_str()];
    }

    return [[PredictionResult alloc] initWithCandidates:candidates
                                              latencyMs:latencyMs
                                            preprocessMs:prediction.timing.preprocessMs
                                             inferenceMs:prediction.timing.inferenceMs
                                                  hasInk:prediction.hasInk
                                                 success:prediction.ok];
}


@end

NS_ASSUME_NONNULL_END
