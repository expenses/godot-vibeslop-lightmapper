#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <vector>

namespace lightmap {
using godot::Vector2;
using godot::Vector3;
using Pixels = std::vector<Vector3>;

// Sebastian Sylvan's least-squares texture seams. Each row represents the
// difference of the two bilinear samples at one point along a shared edge.
class SeamSystem {
    struct Tap {
        int index;
        float weight;
    };
    using Row = std::array<Tap, 8>;
    std::vector<Row> rows;
    std::vector<int> lookup, pixels;
    int width, height;

    void sample(Tap *out, Vector2 p, float sign) {
        int x = std::floor(p.x), y = std::floor(p.y);
        float u = p.x - x, v = p.y - y;
        for (int i = 0; i < 4; ++i) {
            int px = std::clamp(x + (i & 1), 0, width - 1);
            int py = std::clamp(y + (i >> 1), 0, height - 1);
            int pixel = py * width + px;
            int &index = lookup[pixel];
            if (index < 0) {
                index = pixels.size();
                pixels.push_back(pixel);
            }
            out[i] = {index, sign * ((i & 1) ? u : 1 - u) * ((i & 2) ? v : 1 - v)};
        }
    }

    static Vector3 evaluate(const Row &row, const Pixels &x) {
        Vector3 diff;
        for (auto tap : row)
            diff += x[tap.index] * tap.weight;
        return diff;
    }

    // Matrix-free A^T A product, with weight 5 on each seam equation.
    void apply(const Pixels &x, const std::vector<float> &anchors, Pixels &result) const {
        for (size_t i = 0; i < pixels.size(); ++i)
            result[i] = x[i] * anchors[i];
        for (const auto &row : rows) {
            Vector3 diff = evaluate(row, x) * 25.f;
            for (auto tap : row)
                result[tap.index] += diff * tap.weight;
        }
    }

    static double dot(const Pixels &a, const Pixels &b) {
        double sum = 0;
        for (size_t i = 0; i < a.size(); ++i)
            sum += a[i].dot(b[i]);
        return sum;
    }

    double rms(const Pixels &x) const {
        double error = 0;
        for (const auto &row : rows)
            error += evaluate(row, x).length_squared();
        return std::sqrt(error / rows.size());
    }

  public:
    int edges = 0;
    double before = 0, after = 0;
    SeamSystem(int w, int h) : lookup(w * h, -1), width(w), height(h) {}

    void add(Vector2 a, Vector2 b, Vector2 c, Vector2 d) {
        ++edges;
        int count = std::max(6, int(std::ceil(3 * std::max(a.distance_to(b), c.distance_to(d)))));
        for (int i = 0; i < count; ++i) {
            float t = float(i) / (count - 1);
            Row row;
            sample(row.data(), a.lerp(b, t), 1);
            sample(row.data() + 4, c.lerp(d, t), -1);
            rows.push_back(row);
        }
    }

    void solve(Pixels &image, const std::vector<uint8_t> &covered) {
        if (rows.empty())
            return;
        size_t n = pixels.size();
        Pixels x(n), r(n), p(n), ap(n), z(n);
        std::vector<float> anchors(n), diagonal(n);
        for (size_t i = 0; i < n; ++i) {
            x[i] = image[pixels[i]];
            diagonal[i] = anchors[i] = covered[pixels[i]] ? 1.f : 0.1f;
        }
        before = rms(x);
        if (before < 1e-6) {
            after = before;
            return;
        }
        for (const auto &row : rows) {
            for (auto tap : row)
                diagonal[tap.index] += 25.f * tap.weight * tap.weight;
        }
        // Jacobi-preconditioned conjugate gradients on the three channels together.
        apply(x, anchors, ap);
        for (size_t i = 0; i < n; ++i) {
            r[i] = x[i] * anchors[i] - ap[i];
            p[i] = r[i] / diagonal[i];
        }
        double rz = dot(r, p), threshold = rz * 1e-12;
        for (int iter = 0; iter < 128 && rz > threshold; ++iter) {
            apply(p, anchors, ap);
            double denom = dot(p, ap);
            if (denom <= 0)
                break;
            float alpha = rz / denom;
            for (size_t i = 0; i < n; ++i) {
                x[i] += p[i] * alpha;
                r[i] -= ap[i] * alpha;
                z[i] = r[i] / diagonal[i];
            }
            double next = dot(r, z);
            for (size_t i = 0; i < n; ++i)
                p[i] = z[i] + p[i] * float(next / rz);
            rz = next;
        }
        after = rms(x);
        for (size_t i = 0; i < n; ++i)
            image[pixels[i]] = x[i];
    }
};
} // namespace lightmap
