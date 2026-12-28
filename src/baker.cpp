#include "seams.hpp"
#include <cstring>
#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/godot.hpp>
#include <map>

namespace lightmap {
using namespace godot;

struct Vertex {
    Vector3 position, normal;
    Vector2 uv; // Pixel centers are integers.
};

struct Atlas {
    int w, h;
    Pixels pixels;
    PackedVector3Array samples, faces, hit_data;
    bool casts_shadow = true;
    Transform3D world;
    Basis normal_matrix;
    std::vector<uint8_t> covered;
    SeamSystem seams;
    std::map<std::pair<Vector3, Vector3>, std::pair<Vertex, Vertex>> open_edges;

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

    bool triangle(Vertex a, Vertex b, Vertex c) {
        // Godot uses clockwise front faces. Shading normals only classify seams.
        Vector3 normal = (c.position - a.position).cross(b.position - a.position).normalized();
        // Keep BLAS primitive order and the matching UVs together, before
        // rasterization can swap winding or discard a degenerate UV triangle.
        if (casts_shadow && !normal.is_zero_approx()) {
            for (const Vertex *v : {&a, &b, &c})
                faces.push_back(world.xform(v->position));
            hit_data.push_back(normal_matrix.xform(normal).normalized());
            hit_data.push_back(Vector3(a.uv.x, a.uv.y, b.uv.x));
            hit_data.push_back(Vector3(b.uv.y, c.uv.x, c.uv.y));
        }
        float area = (b.uv - a.uv).cross(c.uv - a.uv);
        if (area == 0 || normal.is_zero_approx())
            return false;
        for (Vertex *v : {&a, &b, &c})
            if (v->normal.is_zero_approx())
                v->normal = normal;
        edge(a, b);
        edge(b, c);
        edge(c, a);
        if (area < 0)
            std::swap(b, c);
        Vector2 lo = a.uv.min(b.uv).min(c.uv).ceil();
        Vector2 hi = a.uv.max(b.uv).max(c.uv).floor();
        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                Vector2 p(x, y);
                if ((b.uv - a.uv).cross(p - a.uv) < 0 || (c.uv - b.uv).cross(p - b.uv) < 0 ||
                    (a.uv - c.uv).cross(p - c.uv) < 0)
                    continue;
                covered[y * w + x] = 1;
                float u = (p - a.uv).cross(c.uv - a.uv) / std::abs(area);
                float v = (b.uv - a.uv).cross(p - a.uv) / std::abs(area);
                Vector3 pos = a.position + (b.position - a.position) * u + (c.position - a.position) * v;
                int offset = 2 * (y * w + x);
                samples[offset] = world.xform(pos);
                samples[offset + 1] = normal_matrix.xform(normal).normalized();
            }
        }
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
    }

    static bool rasterize(Atlas &atlas, const Ref<ArrayMesh> &mesh, Rect2i rect, Transform3D world) {
        ERR_FAIL_COND_V(mesh.is_null() || !rect.has_area() || !Rect2i(0, 0, atlas.w, atlas.h).encloses(rect), false);
        ERR_FAIL_COND_V(world.basis.determinant() == 0, false);
        atlas.world = world;
        atlas.normal_matrix = world.basis.inverse().transposed();
        // Match edges across surfaces, but never across unrelated instances.
        atlas.open_edges.clear();
        int triangles = 0;
        for (int s = 0; s < mesh->get_surface_count(); ++s) {
            if (mesh->surface_get_primitive_type(s) != Mesh::PRIMITIVE_TRIANGLES)
                continue;
            Array arrays = mesh->surface_get_arrays(s);
            PackedVector3Array positions = arrays[Mesh::ARRAY_VERTEX];
            PackedVector3Array normals = arrays[Mesh::ARRAY_NORMAL];
            PackedVector2Array uv = arrays[Mesh::ARRAY_TEX_UV2];
            PackedInt32Array indices = arrays[Mesh::ARRAY_INDEX];
            ERR_FAIL_COND_V_MSG(uv.size() != positions.size(), false,
                                "Generate lightmap UV2 before baking.");
            std::vector<Vertex> vertices(positions.size());
            for (int i = 0; i < positions.size(); ++i) {
                ERR_FAIL_COND_V_MSG(!uv[i].is_finite() || uv[i].x < 0 || uv[i].x > 1 || uv[i].y < 0 ||
                                        uv[i].y > 1,
                                    false, "UV2 must be inside the atlas.");
                vertices[i] = {positions[i], normals.is_empty() ? Vector3() : normals[i].normalized(),
                               Vector2(rect.position) + uv[i] * Vector2(rect.size) - Vector2(0.5, 0.5)};
            }
            int count = indices.is_empty() ? positions.size() : indices.size();
            auto vertex = [&](int i) { return vertices[indices.is_empty() ? i : indices[i]]; };
            for (int i = 0; i + 2 < count; i += 3) {
                triangles += atlas.triangle(vertex(i), vertex(i + 1), vertex(i + 2));
            }
        }
        return triangles > 0;
    }

  public:
    static Dictionary bake(const Array &tiles, Vector2i size, Callable shade) {
        ERR_FAIL_COND_V(tiles.is_empty() || !shade.is_valid(), Dictionary());
        ERR_FAIL_COND_V_MSG(size.x < 1 || size.y < 1 || size.x > 8192 || size.y > 8192, Dictionary(),
                            "Invalid atlas size or scene exceeds the 8192px atlas limit.");
        Atlas atlas(size.x, size.y);
        atlas.samples.resize(2 * size.x * size.y);
        atlas.samples.fill(Vector3());
        for (int i = 0; i < tiles.size(); ++i) {
            Dictionary tile = tiles[i];
            atlas.casts_shadow = tile.get("casts_shadow", true);
            ERR_FAIL_COND_V_MSG(!rasterize(atlas, tile["mesh"], tile["rect"], tile["world"]), Dictionary(),
                                "Failed to rasterize mesh " + String(tile["path"]));
        }
        PackedVector3Array lighting = shade.call(atlas.samples, size, atlas.faces, atlas.hit_data);
        ERR_FAIL_COND_V_MSG(lighting.size() != size.x * size.y, Dictionary(), "Direct lighting failed.");
        std::copy_n(lighting.ptr(), lighting.size(), atlas.pixels.begin());
        atlas.dilate();
        atlas.seams.solve(atlas.pixels, atlas.covered);
        static_assert(sizeof(Vector3) == 3 * sizeof(float));
        PackedByteArray bytes;
        bytes.resize(atlas.pixels.size() * sizeof(Vector3));
        std::memcpy(bytes.ptrw(), atlas.pixels.data(), bytes.size());
        Dictionary result;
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
