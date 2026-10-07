//  HandwrittenEngine.hpp
//  hanviet
//
//  Layer 3 — native C++ runner.
//
//  Wraps Tencent NCNN (`ncnn::Net`) for offline handwritten Chinese character
//  recognition (HCCR). The bitmap input is normalized by the *same* C source
//  used by the Python demo and the Android JNI build (`preprocess.c`), so the
//  iOS app produces byte-identical model input ("zero preprocessing drift").
//
//  Pipeline (mirrors demo/inference.py):
//      gray uint8 [w×h] (255 = white paper, 0 = black stroke)
//        -> hccr_preprocess()            [preprocess.c]  -> float[64*64]
//        -> ncnn::Mat (64, 64, 1)  -> input blob  "in0"
//        -> forward                      -> output blob "out0" (3755 logits)
//        -> softmax + top-k              -> charset index -> Chinese character

#ifndef HANVIET_HANDWRITTEN_ENGINE_HPP
#define HANVIET_HANDWRITTEN_ENGINE_HPP

#include <cstdint>
#include <string>
#include <vector>

#include <ncnn/net.h>

namespace hccr {

/// One softmax-ed candidate produced by the model.
struct Candidate {
    std::string character;  ///< UTF-8 encoded character from charset.json
    float probability = 0;  ///< softmax probability in [0, 1]
};

/// Per-stage wall-clock timings (milliseconds).
struct Timing {
    double preprocessMs = 0;  ///< bbox crop + resize + 64x64 normalize (preprocess.c)
    double inferenceMs = 0;   ///< ncnn forward + softmax + top-k
};

/// Result of one recognition call.
struct Prediction {
    bool ok = false;     ///< false => engine not loaded or ncnn failed
    bool hasInk = false; ///< false => canvas was blank (all white), no candidates
    std::vector<Candidate> candidates;  ///< sorted by probability, descending
    Timing timing;
};

class HandwrittenEngine {
public:
    HandwrittenEngine() = default;
    ~HandwrittenEngine();

    // Non-copyable (owns an ncnn::Net).
    HandwrittenEngine(const HandwrittenEngine&) = delete;
    HandwrittenEngine& operator=(const HandwrittenEngine&) = delete;

    /// Load model + charset from absolute filesystem paths (the app bundle).
    /// Returns false if any file fails to load; `lastError()` explains why.
    bool load(const std::string& paramPath,
              const std::string& binPath,
              const std::string& charsetPath,
              int numThreads = 2);

    bool loaded() const { return loaded_; }
    const std::string& lastError() const { return lastError_; }
    size_t numClasses() const { return idxToChar_.size(); }

    /// Recognize one grayscale bitmap.
    /// @param gray  row-major uint8 buffer, length w*h, 255 = white, 0 = stroke.
    /// @param topK  maximum number of candidates to return.
    /// @note `recognize()` uses a local ncnn::Extractor, so concurrent calls
    ///       on one engine instance are safe as long as `load()` is not running.
    Prediction recognize(const uint8_t* gray, int w, int h, int topK = 5) const;

    /// Backwards-compatible constant from preprocess.h.
    static constexpr int kCanvasSize = 64;  // HCCR_CANVAS_SIZE

private:
    /// Minimal, allocation-light reader for charset.json. Only the
    /// `char_to_idx` object is parsed (the sibling `freq` object holds
    /// frequencies with the same key shape and must NOT be mistaken for it).
    bool loadCharset(const std::string& path);

    ncnn::Net net_;
    std::vector<std::string> idxToChar_;  ///< index -> UTF-8 character
    mutable std::string lastError_;       ///< written by const recognize()
    bool loaded_ = false;
};

}  // namespace hccr

#endif  // HANVIET_HANDWRITTEN_ENGINE_HPP
