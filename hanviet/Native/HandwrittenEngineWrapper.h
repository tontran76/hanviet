//
//  HandwrittenEngineWrapper.h
//  hanviet
//
//  Layer 2 — Objective-C bridging surface consumed by Swift through
//  hanviet-Bridging-Header.h. Only plain Objective-C types are exposed here;
//  all C++ (HandwrittenEngine / ncnn) stays behind the .mm implementation.
//
//  Swift call sites:
//      let engine = HandwrittenEngineWrapper(paramPath:p, binPath:b, charsetPath:c)
//      let result = engine.recognizeCharacter(from: uiImage)
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One candidate produced by the model (character + softmax probability).
@interface PredictionCandidate : NSObject

@property (nonatomic, copy, readonly) NSString *character;   ///< e.g. "永"
@property (nonatomic, readonly) float probability;           ///< 0.0 ... 1.0

- (instancetype)initWithCharacter:(NSString *)character
                      probability:(float)probability NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

/// Full result of one recognition call, including per-stage latency.
@interface PredictionResult : NSObject

/// Candidates sorted by probability, descending. Empty when the canvas is blank.
@property (nonatomic, copy, readonly) NSArray<PredictionCandidate *> *candidates;
/// Convenience: candidates.firstObject.character, nil when there is no ink.
@property (nonatomic, copy, readonly, nullable) NSString *topCharacter;

/// Total wall clock for raster + preprocess + NCNN forward (milliseconds).
@property (nonatomic, readonly) double latencyMs;
/// preprocess.c stage only (milliseconds).
@property (nonatomic, readonly) double preprocessMs;
/// NCNN forward + softmax + top-k only (milliseconds).
@property (nonatomic, readonly) double inferenceMs;

/// NO when the input bitmap contained no strokes (all white).
@property (nonatomic, readonly) BOOL hasInk;
/// NO when the engine failed (not loaded, ncnn error, bad bitmap).
@property (nonatomic, readonly, getter=isSuccess) BOOL success;

- (instancetype)initWithCandidates:(NSArray<PredictionCandidate *> *)candidates
                         latencyMs:(double)latencyMs
                       preprocessMs:(double)preprocessMs
                        inferenceMs:(double)inferenceMs
                             hasInk:(BOOL)hasInk
                            success:(BOOL)success NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

/// Objective-C++ facade over the Layer 3 C++ engine (HandwrittenEngine).
/// Cheap to construct; call -initWithParamPath:binPath:charsetPath: once and
/// reuse the instance from a serial background queue.
@interface HandwrittenEngineWrapper : NSObject

/// Loads model.ncnn.param / model.ncnn.bin / charset.json from absolute
/// filesystem paths (typically Bundle.main paths). Returns nil on failure.
- (nullable instancetype)initWithParamPath:(NSString *)paramPath
                                   binPath:(NSString *)binPath
                             charsetPath:(NSString *)charsetPath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// YES once the NCNN net and charset are loaded.
@property (nonatomic, readonly, getter=isReady) BOOL ready;
/// Human readable load/last inference error ("" when none).
@property (nonatomic, copy, readonly) NSString *lastError;

/// Rasterizes the UIImage to grayscale and runs preprocess.c + NCNN.
/// Call from a background queue — this blocks for the duration of the model
/// forward pass (target: < 5 ms on A-series silicon).
- (PredictionResult *)recognizeCharacterFromImage:(UIImage *)image
    NS_SWIFT_NAME(recognizeCharacter(from:));

@end

NS_ASSUME_NONNULL_END
