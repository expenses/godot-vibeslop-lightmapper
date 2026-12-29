#include "seams.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/godot.hpp>
#include <functional>
#include <unordered_map>
#include <vector>

namespace lightmap {
using namespace godot;

struct Vertex {
    Vector3 position, normal;
    Vector2 uv; // Atlas UV2; pixel centers are integers.
    Vector2 uv1;
    Vector4 tangent;
};

// std430 layout: one vertex shared by every triangle referencing it.
struct SampleVertex {
    Vector4 position; // World space.
    Vector4 uv;       // UV1.xy; atlas UV2.xy in zw.
    Vector4 normal;   // World-space shading normal.
    Vector4 tangent;  // World-space tangent and handedness.
};
struct SampleTri {
    uint32_t a, b, c, material_and_uv2;
};
// The high bit marks triangles without UV2; the remaining bits are the material ID.
constexpr uint32_t NO_UV2 = uint32_t(1) << 31;
static_assert(sizeof(SampleVertex) == 64 && sizeof(SampleTri) == 16);

// Edge lookup compares exact vertex positions; hashing must do the same.
struct EdgeHash {
    size_t operator()(const std::pair<Vector3, Vector3> &edge) const {
        std::hash<real_t> hash_coordinate;
        size_t hash = 0;
        constexpr size_t MULTIPLIER = 31;
        for (const Vector3 &p : {edge.first, edge.second})
            for (real_t coordinate : {p.x, p.y, p.z})
                hash = hash * MULTIPLIER + hash_coordinate(coordinate);
        return hash;
    }
};

struct Atlas {
    int w, h;
    Pixels pixels;
    PackedVector3Array positions;
    std::vector<uint32_t> indices;
    std::vector<SampleVertex> sample_vertices;
    std::vector<SampleTri> sample_tris;
    bool has_uv2 = true;
    uint32_t material_id = 0;
    Transform3D world;
    std::vector<uint8_t> covered;
    SeamSystem seams;
    std::unordered_map<std::pair<Vector3, Vector3>, std::pair<Vertex, Vertex>, EdgeHash> open_edges;

    Atlas(int width, int height) : w(width), h(height), pixels(w * h), covered(w * h), seams(w, h) {}

    void edge(Vertex a, Vertex b) {
        auto it = open_edges.find({b.position, a.position});
        if (it == open_edges.end()) {
            open_edges.emplace(std::make_pair(a.position, b.position), std::make_pair(a, b));
            return;
        }
        const auto &[d, c] = it->second;
        if ((a.uv != c.uv || b.uv != d.uv) && a.normal.dot(c.normal) > 0.9f &&
            b.normal.dot(d.normal) > 0.9f) {
            seams.add(a.uv, b.uv, c.uv, d.uv);
        }
        open_edges.erase(it);
    }

    bool triangle(Vertex a, Vertex b, Vertex c, uint32_t ia, uint32_t ib, uint32_t ic) {
        // Godot uses clockwise front faces. Shading normals only classify seams.
        Vector3 normal = (c.position - a.position).cross(b.position - a.position).normalized();
        if (normal.is_zero_approx()) return false;
        // No second triangle list: the BLAS primitive ID is the index here.
        for (uint32_t i : {ia, ib, ic}) indices.push_back(i);
        float area = (b.uv - a.uv).cross(c.uv - a.uv);
        bool receiver = has_uv2 && area != 0.0f;
        sample_tris.push_back({ia, ib, ic, material_id | (receiver ? 0u : NO_UV2)});
        if (!receiver) return false;
        for (Vertex *v : {&a, &b, &c})
            if (v->normal.is_zero_approx()) v->normal = normal;
        edge(a, b);
        edge(b, c);
        edge(c, a);
        return true;
    }

    void dilate() {
        // Seed the gutter from covered pixels only, never from earlier writes.
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                if (covered[y * w + x])
                    continue;
                Vector3 sum;
                int count = 0;
                for (int j = std::max(y - 1, 0); j <= std::min(y + 1, h - 1); ++j) {
                    for (int i = std::max(x - 1, 0); i <= std::min(x + 1, w - 1); ++i) {
                        if (covered[j * w + i]) {
                            sum += pixels[j * w + i];
                            ++count;
                        }
                    }
                }
                if (count)
                    pixels[y * w + x] = sum / count;
            }
    }
};

class SunAtlasBaker : public RefCounted {
    GDCLASS(SunAtlasBaker, RefCounted)
  protected:
    static void _bind_methods() {
        ClassDB::bind_static_method("SunAtlasBaker", D_METHOD("bake", "tiles", "size", "shade"),
                                    &SunAtlasBaker::bake);
        ClassDB::bind_static_method("SunAtlasBaker", D_METHOD("environment_alias", "image"),
                                    &SunAtlasBaker::environment_alias);
    }

    static bool rasterize(Atlas &atlas, const Ref<Mesh> &mesh, Rect2i rect, Transform3D world, const PackedInt32Array &material_ids) {
        ERR_FAIL_COND_V(mesh.is_null() || (atlas.has_uv2 && (!rect.has_area() || !Rect2i(0, 0, atlas.w, atlas.h).encloses(rect))), false);
        ERR_FAIL_COND_V(material_ids.size() != mesh->get_surface_count(), false);
        ERR_FAIL_COND_V(world.basis.determinant() == 0, false);
        atlas.world = world;
        // Match edges across surfaces, but never across unrelated instances.
        atlas.open_edges.clear();
        int triangles = 0;
        for (int s = 0; s < mesh->get_surface_count(); ++s) {
            Ref<ArrayMesh> array_mesh = mesh;
            if (array_mesh.is_valid() && array_mesh->surface_get_primitive_type(s) != Mesh::PRIMITIVE_TRIANGLES)
                continue;
            Array arrays = mesh->surface_get_arrays(s);
            PackedVector3Array positions = arrays[Mesh::ARRAY_VERTEX];
            PackedVector3Array normals = arrays[Mesh::ARRAY_NORMAL];
            PackedVector2Array uv = arrays[Mesh::ARRAY_TEX_UV2];
            PackedVector2Array uv1 = arrays[Mesh::ARRAY_TEX_UV];
            PackedFloat32Array tangents = arrays[Mesh::ARRAY_TANGENT];
            PackedInt32Array indices = arrays[Mesh::ARRAY_INDEX];
            ERR_FAIL_COND_V_MSG(atlas.has_uv2 && uv.size() != positions.size(), false,
                                "Generate lightmap UV2 before baking.");
            ERR_FAIL_COND_V_MSG(!uv1.is_empty() && uv1.size() != positions.size(), false, "Invalid UV1 array.");
            ERR_FAIL_COND_V_MSG(!tangents.is_empty() && tangents.size() != positions.size() * 4, false, "Invalid tangents.");
            atlas.material_id = uint32_t(material_ids[s]);
            std::vector<Vertex> vertices(positions.size());
            for (int i = 0; i < positions.size(); ++i) {
                if (atlas.has_uv2)
                    ERR_FAIL_COND_V_MSG(!uv[i].is_finite() || uv[i].x < 0 || uv[i].x > 1 || uv[i].y < 0 ||
                                            uv[i].y > 1, false, "UV2 must be inside the atlas.");
                vertices[i] = {positions[i], normals.is_empty() ? Vector3() : normals[i].normalized(),
                               atlas.has_uv2 ? Vector2(rect.position) + uv[i] * Vector2(rect.size) - Vector2(0.5, 0.5) : Vector2(),
                               uv1.is_empty() ? Vector2() : uv1[i],
                               tangents.is_empty() ? Vector4() : Vector4(tangents[4*i], tangents[4*i+1], tangents[4*i+2], tangents[4*i+3])};
            }
            const uint32_t base = atlas.sample_vertices.size();
            for (const Vertex &v : vertices) {
                Vector3 p = world.xform(v.position);
                Vector3 n = world.basis.inverse().transposed().xform(v.normal).normalized();
                Vector3 t = world.basis.xform(Vector3(v.tangent.x, v.tangent.y, v.tangent.z)).normalized();
                float handedness = v.tangent.w * (world.basis.determinant() < 0 ? -1.0f : 1.0f);
                atlas.sample_vertices.push_back({Vector4(p.x, p.y, p.z, 0), Vector4(v.uv1.x, v.uv1.y, v.uv.x, v.uv.y),
                                                 Vector4(n.x, n.y, n.z, 0), Vector4(t.x, t.y, t.z, handedness)});
                atlas.positions.push_back(p);
            }
            int count = indices.is_empty() ? positions.size() : indices.size();
            auto index = [&](int i) { return uint32_t(indices.is_empty() ? i : indices[i]); };
            for (int i = 0; i + 2 < count; i += 3) {
                triangles += atlas.triangle(vertices[index(i)], vertices[index(i + 1)], vertices[index(i + 2)],
                                             base + index(i), base + index(i + 1), base + index(i + 2));
            }
        }
        return atlas.has_uv2 ? triangles > 0 : true;
    }

  public:
    // Alias probability is luminance times the exact solid angle of a
    // lat-long pixel. inv_pdf converts its discrete probability to sr^-1.
    static PackedByteArray environment_alias(const Ref<Image> &image) {
        ERR_FAIL_COND_V_MSG(image.is_null() || image->get_format() != Image::FORMAT_RGBAF,
                            PackedByteArray(), "Environment map must be a linear RGBAF image.");
        constexpr double PI = 3.14159265358979323846;
        const int w = image->get_width(), h = image->get_height();
        ERR_FAIL_COND_V(w <= 0 || h <= 0, PackedByteArray());
        const size_t n = size_t(w) * h;
        PackedByteArray pixels = image->get_data();
        ERR_FAIL_COND_V(size_t(pixels.size()) != n * 4 * sizeof(float), PackedByteArray());
        struct Alias { float threshold, inv_pdf; uint32_t fallback; };
        static_assert(sizeof(Alias) == 12);
        std::vector<Alias> aliases(n);
        std::vector<double> weights(n);
        double sum = 0.0;
        for (int y = 0; y < h; ++y) {
            const double theta0 = PI * y / h, theta1 = PI * (y + 1) / h;
            const double solid_angle = (std::cos(theta0) - std::cos(theta1)) * (2.0 * PI / w);
            for (int x = 0; x < w; ++x) {
                const size_t i = size_t(y) * w + x;
                float rgba[4];
                std::memcpy(rgba, pixels.ptr() + i * sizeof(rgba), sizeof(rgba));
                for (int channel = 0; channel < 3; ++channel)
                    ERR_FAIL_COND_V_MSG(!std::isfinite(rgba[channel]) || rgba[channel] < 0.0f,
                                        PackedByteArray(), "Environment RGB must be finite and nonnegative.");
                const double luminance = 0.2126 * rgba[0] + 0.7152 * rgba[1] + 0.0722 * rgba[2];
                weights[i] = luminance * solid_angle;
                sum += weights[i];
            }
        }
        ERR_FAIL_COND_V_MSG(!std::isfinite(sum) || sum <= 0.0, PackedByteArray(),
                            "Environment map must contain positive radiance.");
        std::vector<uint32_t> small, large;
        small.reserve(n);
        large.reserve(n);
        const double mean = sum / n;
        for (size_t i = 0; i < n; ++i) {
            const int y = int(i / w);
            const double solid_angle = (std::cos(PI * y / h) - std::cos(PI * (y + 1) / h)) * (2.0 * PI / w);
            aliases[i] = {float(weights[i] / mean),
                          weights[i] > 0.0 ? float(solid_angle * sum / weights[i]) : 0.0f, uint32_t(i)};
            (aliases[i].threshold < 1.0f ? small : large).push_back(uint32_t(i));
        }
        while (!small.empty() && !large.empty()) {
            uint32_t s = small.back(), l = large.back();
            small.pop_back();
            large.pop_back();
            aliases[s].fallback = l;
            aliases[l].threshold += aliases[s].threshold - 1.0f;
            (aliases[l].threshold < 1.0f ? small : large).push_back(l);
        }
        for (uint32_t i : small) aliases[i].threshold = 1.0f;
        for (uint32_t i : large) aliases[i].threshold = 1.0f;
        PackedByteArray result;
        result.resize(n * sizeof(Alias));
        std::memcpy(result.ptrw(), aliases.data(), result.size());
        return result;
    }

    static Dictionary bake(const Array &tiles, Vector2i size, Callable shade) {
        ERR_FAIL_COND_V(tiles.is_empty() || !shade.is_valid(), Dictionary());
        ERR_FAIL_COND_V_MSG(size.x < 1 || size.y < 1 || size.x > 8192 || size.y > 8192, Dictionary(),
                            "Invalid atlas size or scene exceeds the 8192px atlas limit.");
        Atlas atlas(size.x, size.y);
        for (int i = 0; i < tiles.size(); ++i) {
            Dictionary tile = tiles[i];
            atlas.has_uv2 = !bool(tile.get("shadow_only", false));
            ERR_FAIL_COND_V_MSG(!rasterize(atlas, tile["mesh"], tile.get("rect", Rect2i()), tile["world"], tile["material_ids"]), Dictionary(),
                                "Failed to rasterize mesh " + String(tile["path"]));
        }
        PackedByteArray vertices, tris, indices;
        vertices.resize(atlas.sample_vertices.size() * sizeof(SampleVertex));
        tris.resize(atlas.sample_tris.size() * sizeof(SampleTri));
        indices.resize(atlas.indices.size() * sizeof(uint32_t));
        std::memcpy(vertices.ptrw(), atlas.sample_vertices.data(), vertices.size());
        std::memcpy(tris.ptrw(), atlas.sample_tris.data(), tris.size());
        std::memcpy(indices.ptrw(), atlas.indices.data(), indices.size());
        Dictionary result = shade.call(vertices, tris, size, atlas.positions, indices);
        ERR_FAIL_COND_V_MSG(!result.has("lighting") || !result.has("location_bitmasks"), Dictionary(), "Lightmap trace failed.");
        PackedVector3Array lighting = result["lighting"];
        PackedInt64Array masks = result["location_bitmasks"];
        ERR_FAIL_COND_V_MSG(lighting.size() != size.x * size.y || masks.size() != lighting.size(), Dictionary(),
                            "Lightmap trace returned an incorrect atlas size.");
        for (int i = 0; i < masks.size(); ++i)
            atlas.covered[i] = masks[i] != 0;
        std::copy_n(lighting.ptr(), lighting.size(), atlas.pixels.begin());
        atlas.dilate();
        atlas.seams.solve(atlas.pixels, atlas.covered);
        static_assert(sizeof(Vector3) == 3 * sizeof(float));
        PackedByteArray bytes;
        bytes.resize(atlas.pixels.size() * sizeof(Vector3));
        std::memcpy(bytes.ptrw(), atlas.pixels.data(), bytes.size());
        result.clear();
        result["image"] = Image::create_from_data(size.x, size.y, false, Image::FORMAT_RGBF, bytes);
        result["seams"] = atlas.seams.edges;
        result["rms_before"] = atlas.seams.before;
        result["rms_after"] = atlas.seams.after;
        return result;
    }
};
} // namespace lightmap

extern "C" GDExtensionBool GDE_EXPORT lightmap_init(GDExtensionInterfaceGetProcAddress get_proc,
                                                    GDExtensionClassLibraryPtr library,
                                                    GDExtensionInitialization *init) {
    using namespace godot;
    GDExtensionBinding::InitObject binding(get_proc, library, init);
    binding.register_initializer([](ModuleInitializationLevel level) {
        if (level == MODULE_INITIALIZATION_LEVEL_SCENE)
            GDREGISTER_CLASS(lightmap::SunAtlasBaker);
    });
    binding.register_terminator([](ModuleInitializationLevel) {});
    binding.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return binding.init();
}
