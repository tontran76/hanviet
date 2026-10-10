//  engine_smoke.cpp — host-side smoke test for the Layer 3 engine.
//
//  Compiles HandwrittenEngine.cpp + preprocess.c exactly as the iOS target
//  does, links the macOS slice of ncnn.xcframework, and runs the real model
//  on synthetic strokes. Not shipped with the app.
//
//  Build & run: scripts/native_smoke.sh  (runs both shipped models)
//
//  Usage: engine_smoke [dir [param [bin [charset [expectedClasses]]]]]
//    defaults: hanviet/Model model.ncnn.param model.ncnn.bin charset.json 3755
//    traditional: hanviet/ModelTraditional model-trad.ncnn.param
//                 model-trad.ncnn.bin charset-trad.json 4803

#include <chrono>
#include <cstdio>
#include <string>
#include <vector>

#include "HandwrittenEngine.hpp"

namespace {

using Image = std::vector<uint8_t>;

void fillRect(Image& img, int W, int x0, int y0, int x1, int y1, uint8_t v) {
    for (int y = y0; y <= y1; ++y)
        for (int x = x0; x <= x1; ++x) img[static_cast<size_t>(y) * W + x] = v;
}

void printCandidates(const char* label, const hccr::Prediction& p, double totalMs) {
    std::printf("%-22s ok=%d hasInk=%d total=%.3f ms (preprocess=%.3f ncnn=%.3f)\n",
                label, p.ok, p.hasInk, totalMs, p.timing.preprocessMs, p.timing.inferenceMs);
    for (const hccr::Candidate& c : p.candidates) {
        std::printf("      %s  %.1f%%\n", c.character.c_str(), c.probability * 100.0f);
    }
}

}  // namespace

int main(int argc, char** argv) {
    const std::string dir = argc > 1 ? argv[1] : "hanviet/Model";
    const std::string paramName = argc > 2 ? argv[2] : "model.ncnn.param";
    const std::string binName = argc > 3 ? argv[3] : "model.ncnn.bin";
    const std::string charsetName = argc > 4 ? argv[4] : "charset.json";
    const size_t expectedClasses = argc > 5 ? static_cast<size_t>(std::stoul(argv[5])) : 3755;

    std::printf("model: %s/%s (charset %s, expect %zu classes)\n",
                dir.c_str(), paramName.c_str(), charsetName.c_str(), expectedClasses);

    hccr::HandwrittenEngine engine;
    if (!engine.load(dir + "/" + paramName, dir + "/" + binName,
                     dir + "/" + charsetName)) {
        std::printf("LOAD FAILED: %s\n", engine.lastError().c_str());
        return 1;
    }
    std::printf("engine loaded, classes=%zu\n", engine.numClasses());
    if (engine.numClasses() != expectedClasses) {
        std::printf("FAIL: expected %zu classes\n", expectedClasses);
        return 1;
    }

    const int W = 256, H = 256;

    // --- Test 1: 一 (single horizontal stroke) ---
    {
        Image img(static_cast<size_t>(W) * H, 255);
        fillRect(img, W, 60, 118, 195, 137, 20);
        auto t0 = std::chrono::steady_clock::now();
        hccr::Prediction p = engine.recognize(img.data(), W, H, 5);
        double ms = std::chrono::duration<double, std::milli>(
                        std::chrono::steady_clock::now() - t0).count();
        printCandidates("[1] horizontal (yi)", p, ms);
        if (!p.ok || !p.hasInk || p.candidates.empty()) {
            std::printf("FAIL: no prediction for horizontal stroke\n");
            return 1;
        }
    }

    // --- Test 2: 十 (cross) ---
    {
        Image img(static_cast<size_t>(W) * H, 255);
        fillRect(img, W, 60, 124, 195, 133, 20);
        fillRect(img, W, 124, 55, 133, 200, 20);
        hccr::Prediction p = engine.recognize(img.data(), W, H, 5);
        printCandidates("[2] cross (shi)", p, 0);
        if (!p.ok || p.candidates.empty()) {
            std::printf("FAIL: no prediction for cross\n");
            return 1;
        }
    }

    // --- Test 3: blank canvas -> hasInk = false ---
    {
        Image img(static_cast<size_t>(W) * H, 255);
        hccr::Prediction p = engine.recognize(img.data(), W, H, 5);
        std::printf("[3] blank: ok=%d hasInk=%d candidates=%zu\n", p.ok, p.hasInk,
                    p.candidates.size());
        if (!p.ok || p.hasInk || !p.candidates.empty()) {
            std::printf("FAIL: blank canvas should yield hasInk=0, no candidates\n");
            return 1;
        }
    }

    // --- Test 4: latency benchmark (target < 5 ms) ---
    {
        Image img(static_cast<size_t>(W) * H, 255);
        fillRect(img, W, 60, 118, 195, 137, 20);
        engine.recognize(img.data(), W, H, 5);  // warm-up
        const int N = 50;
        double total = 0, pre = 0, fwd = 0;
        for (int i = 0; i < N; ++i) {
            hccr::Prediction p = engine.recognize(img.data(), W, H, 5);
            total += p.timing.preprocessMs + p.timing.inferenceMs;
            pre += p.timing.preprocessMs;
            fwd += p.timing.inferenceMs;
        }
        std::printf("[4] avg over %d runs: total=%.3f ms (preprocess=%.3f ncnn=%.3f)\n",
                    N, total / N, pre / N, fwd / N);
        std::printf("%s (host CPU; device A-series is typically faster)\n",
                    (total / N) < 5.0 ? "PASS: under 5 ms target" : "NOTE: above 5 ms on host");
    }

    std::printf("ALL SMOKE TESTS PASSED\n");
    return 0;
}
