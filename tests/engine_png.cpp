//  engine_png.cpp — host-side helper: run an arbitrary PGM image (P5,
//  8-bit gray, white bg / dark ink — the app canvas polarity) through
//  the real HandwrittenEngine, exactly as the app would. Not shipped;
//  used to compare the deployed INT8 net vs the fp32 export on real
//  user drawings.
//
//  Usage: engine_png <dir> <param> <bin> <charset> <image.pgm> [topk]

#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "HandwrittenEngine.hpp"

static bool readPGM(const char* path, std::vector<uint8_t>& out, int& W, int& H) {
    FILE* f = std::fopen(path, "rb");
    if (!f) return false;
    char magic[3] = {0};
    if (std::fscanf(f, "%2s", magic) != 1 || magic[0] != (char)80 || magic[1] != (char)53) {
        std::fclose(f); return false;   // P5
    }
    int c;
    auto nextInt = [&]() {
        do { c = std::fgetc(f); if (c == (char)35) { while (c != 10 && c != EOF) c = std::fgetc(f); } }
        while (c == (char)32 || c == 10 || c == 9 || c == 13);
        int v = 0;
        while (c >= 48 && c <= 57) { v = v * 10 + (c - 48); c = std::fgetc(f); }
        return v;
    };
    W = nextInt(); H = nextInt(); (void)nextInt();  // width, height, maxval
    // nextInt already consumed the whitespace before the raster
    out.resize(static_cast<size_t>(W) * H);
    size_t got = std::fread(out.data(), 1, out.size(), f);
    std::fclose(f);
    return got == out.size();
}

int main(int argc, char** argv) {
    if (argc < 6) {
        std::fprintf(stderr, "usage: %s <dir> <param> <bin> <charset> <image.pgm> [topk]\n", argv[0]);
        return 2;
    }
    std::string dir = argv[1];
    int topk = argc > 6 ? std::atoi(argv[6]) : 5;

    std::vector<uint8_t> img; int W = 0, H = 0;
    if (!readPGM(argv[5], img, W, H)) {
        std::fprintf(stderr, "failed to read PGM: %s\n", argv[5]);
        return 1;
    }
    std::printf("image %s: %dx%d\n", argv[5], W, H);

    hccr::HandwrittenEngine engine;
    if (!engine.load(dir + "/" + argv[2], dir + "/" + argv[3], dir + "/" + argv[4])) {
        std::fprintf(stderr, "LOAD FAILED: %s\n", engine.lastError().c_str());
        return 1;
    }
    hccr::Prediction p = engine.recognize(img.data(), W, H, topk);
    std::printf("ok=%d hasInk=%d preprocess=%.3fms ncnn=%.3fms\n",
                p.ok, p.hasInk, p.timing.preprocessMs, p.timing.inferenceMs);
    for (const hccr::Candidate& c : p.candidates)
        std::printf("  %s  %.1f%%\n", c.character.c_str(), c.probability * 100.0f);
    return 0;
}
