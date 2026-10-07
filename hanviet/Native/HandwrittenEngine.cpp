//  HandwrittenEngine.cpp
//  hanviet
//
//  Layer 3 implementation — NCNN net lifecycle + preprocess.c invocation.

#include "HandwrittenEngine.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <numeric>

#include "preprocess.h"  // hccr_preprocess — shared with Python/Android

namespace hccr {
namespace {

using Clock = std::chrono::steady_clock;

double msSince(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

std::string readFile(const std::string& path, std::string& error) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) {
        error = "cannot open " + path;
        return {};
    }
    std::fseek(f, 0, SEEK_END);
    long size = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (size <= 0) {
        std::fclose(f);
        error = "empty file " + path;
        return {};
    }
    std::string data;
    data.resize(static_cast<size_t>(size));
    size_t got = std::fread(&data[0], 1, static_cast<size_t>(size), f);
    std::fclose(f);
    if (got != static_cast<size_t>(size)) {
        error = "short read " + path;
        return {};
    }
    return data;
}

void skipWs(const std::string& s, size_t& i) {
    while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) ++i;
}

/// Append one decoded JSON string body (starting just after the opening
/// quote) as UTF-8; leaves `i` on the closing quote, caller advances past it.
void appendJsonString(const std::string& s, size_t& i, std::string& out) {
    while (i < s.size() && s[i] != '"') {
        if (s[i] == '\\' && i + 1 < s.size()) {
            char esc = s[i + 1];
            i += 2;
            switch (esc) {
                case 'n': out += '\n'; break;
                case 't': out += '\t'; break;
                case 'r': out += '\r'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'u': {
                    // \uXXXX (BMP; charset.json is plain UTF-8 — this is defensive)
                    if (i + 4 > s.size()) return;
                    unsigned code = 0;
                    for (int k = 0; k < 4; ++k) {
                        char c = s[i + static_cast<size_t>(k)];
                        code <<= 4;
                        if (c >= '0' && c <= '9') code |= static_cast<unsigned>(c - '0');
                        else if (c >= 'a' && c <= 'f') code |= static_cast<unsigned>(c - 'a' + 10);
                        else if (c >= 'A' && c <= 'F') code |= static_cast<unsigned>(c - 'A' + 10);
                        else return;
                    }
                    i += 4;
                    if (code < 0x80) {
                        out += static_cast<char>(code);
                    } else if (code < 0x800) {
                        out += static_cast<char>(0xC0 | (code >> 6));
                        out += static_cast<char>(0x80 | (code & 0x3F));
                    } else {
                        out += static_cast<char>(0xE0 | (code >> 12));
                        out += static_cast<char>(0x80 | ((code >> 6) & 0x3F));
                        out += static_cast<char>(0x80 | (code & 0x3F));
                    }
                    break;
                }
                default: out += esc; break;  // \" \\ / and anything else
            }
        } else {
            out += s[i++];
        }
    }
    ++i;  // consume closing quote
}

}  // namespace

HandwrittenEngine::~HandwrittenEngine() = default;

bool HandwrittenEngine::loadCharset(const std::string& path) {
    std::string err;
    std::string json = readFile(path, err);
    if (json.empty()) {
        lastError_ = err;
        return false;
    }

    // Locate the `char_to_idx` member only — never parse `freq`/`skipped`
    // (both are sibling objects whose keys are also characters).
    size_t pos = json.find("\"char_to_idx\"");
    if (pos == std::string::npos) {
        lastError_ = "charset.json has no char_to_idx";
        return false;
    }
    pos += std::strlen("\"char_to_idx\"");
    skipWs(json, pos);
    if (pos >= json.size() || json[pos] != ':') {
        lastError_ = "charset.json malformed after char_to_idx";
        return false;
    }
    ++pos;
    skipWs(json, pos);
    if (pos >= json.size() || json[pos] != '{') {
        lastError_ = "char_to_idx is not an object";
        return false;
    }
    ++pos;

    // Pre-size from num_classes when present.
    idxToChar_.clear();
    {
        size_t npos = json.find("\"num_classes\"");
        if (npos != std::string::npos) {
            npos += std::strlen("\"num_classes\"");
            skipWs(json, npos);
            if (npos < json.size() && json[npos] == ':') {
                ++npos;
                skipWs(json, npos);
                long n = 0;
                bool any = false;
                while (npos < json.size() && json[npos] >= '0' && json[npos] <= '9') {
                    n = n * 10 + (json[npos] - '0');
                    ++npos;
                    any = true;
                }
                if (any && n > 0 && n < 1000000) idxToChar_.resize(static_cast<size_t>(n));
            }
        }
    }

    size_t pairs = 0;
    while (true) {
        skipWs(json, pos);
        if (pos >= json.size()) {
            lastError_ = "charset.json truncated inside char_to_idx";
            return false;
        }
        if (json[pos] == '}') break;
        if (json[pos] == ',') { ++pos; continue; }
        if (json[pos] != '"') {
            lastError_ = "charset.json unexpected token in char_to_idx";
            return false;
        }
        ++pos;
        std::string ch;
        appendJsonString(json, pos, ch);
        skipWs(json, pos);
        if (pos >= json.size() || json[pos] != ':') {
            lastError_ = "charset.json missing ':' in char_to_idx";
            return false;
        }
        ++pos;
        skipWs(json, pos);
        long idx = 0;
        bool neg = false;
        if (pos < json.size() && json[pos] == '-') { neg = true; ++pos; }
        bool any = false;
        while (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
            idx = idx * 10 + (json[pos] - '0');
            ++pos;
            any = true;
        }
        if (!any) {
            lastError_ = "charset.json bad index in char_to_idx";
            return false;
        }
        if (neg) idx = -idx;
        if (idx >= 0) {
            size_t u = static_cast<size_t>(idx);
            if (u >= idxToChar_.size()) idxToChar_.resize(u + 1);
            idxToChar_[u] = ch;
        }
        ++pairs;
    }

    if (pairs == 0 || idxToChar_.empty()) {
        lastError_ = "charset.json char_to_idx is empty";
        return false;
    }
    return true;
}

bool HandwrittenEngine::load(const std::string& paramPath,
                             const std::string& binPath,
                             const std::string& charsetPath,
                             int numThreads) {
    loaded_ = false;
    lastError_.clear();

    // Charset first: on any later failure the net is left untouched below.
    if (!loadCharset(charsetPath)) {
        return false;
    }

    ncnn::Net& net = net_;  // ncnn::Net is neither copyable nor movable
    net.opt.use_vulkan_compute = false;  // iOS: CPU only (A-series NEON)
    net.opt.num_threads = std::max(1, numThreads);
    net.opt.use_packing_layout = true;

    if (net.load_param(paramPath.c_str()) != 0) {
        lastError_ = "load_param failed: " + paramPath;
        return false;
    }
    if (net.load_model(binPath.c_str()) != 0) {
        lastError_ = "load_model failed: " + binPath;
        return false;
    }

    loaded_ = true;
    return true;
}

Prediction HandwrittenEngine::recognize(const uint8_t* gray, int w, int h, int topK) const {
    Prediction result;
    if (!loaded_ || gray == nullptr || w <= 0 || h <= 0) return result;

    // ---- Stage 1: shared C preprocessing (bbox -> 56px content -> 64x64) ----
    float input[HCCR_CANVAS_SIZE * HCCR_CANVAS_SIZE];
    Clock::time_point t0 = Clock::now();
    int hasInk = hccr_preprocess(gray, w, h, input);
    result.timing.preprocessMs = msSince(t0);
    if (!hasInk) {
        // Blank canvas: preprocess zeroed `input`; success, but nothing to rank.
        result.ok = true;
        result.hasInk = false;
        return result;
    }
    result.hasInk = true;

    // ---- Stage 2: NCNN forward ----
    Clock::time_point t1 = Clock::now();
    ncnn::Mat in(HCCR_CANVAS_SIZE, HCCR_CANVAS_SIZE, 1);
    if (in.empty()) return result;
    std::memcpy(in.data, input, sizeof(input));

    ncnn::Extractor ex = net_.create_extractor();
    if (ex.input("in0", in) != 0) {
        lastError_ = "ncnn input failed";
        return result;
    }
    ncnn::Mat out;
    if (ex.extract("out0", out) != 0 || out.w <= 0) {
        lastError_ = "ncnn extract failed";
        return result;
    }

    // ---- Stage 3: softmax over logits (matches demo/inference.py) ----
    const int count = out.w;
    const float* logits = static_cast<const float*>(out.data);
    float maxLogit = logits[0];
    for (int i = 1; i < count; ++i) maxLogit = std::max(maxLogit, logits[i]);

    std::vector<float> probs(static_cast<size_t>(count));
    float total = 0;
    for (int i = 0; i < count; ++i) {
        float p = std::exp(logits[i] - maxLogit);
        probs[static_cast<size_t>(i)] = p;
        total += p;
    }
    if (total <= 0) return result;
    for (float& p : probs) p /= total;

    // ---- Stage 4: top-k + index -> character mapping ----
    const int k = std::min(std::max(1, topK), count);
    std::vector<int> indices(static_cast<size_t>(count));
    std::iota(indices.begin(), indices.end(), 0);
    std::partial_sort(
        indices.begin(), indices.begin() + k, indices.end(),
        [&probs](int a, int b) { return probs[static_cast<size_t>(a)] > probs[static_cast<size_t>(b)]; });

    result.candidates.reserve(static_cast<size_t>(k));
    for (int i = 0; i < k; ++i) {
        int idx = indices[static_cast<size_t>(i)];
        Candidate c;
        if (idx >= 0 && static_cast<size_t>(idx) < idxToChar_.size() &&
            !idxToChar_[static_cast<size_t>(idx)].empty()) {
            c.character = idxToChar_[static_cast<size_t>(idx)];
        } else {
            c.character = "?";  // charset/index mismatch guard
        }
        c.probability = probs[static_cast<size_t>(idx)];
        result.candidates.push_back(std::move(c));
    }

    result.timing.inferenceMs = msSince(t1);
    result.ok = true;
    return result;
}



}  // namespace hccr
