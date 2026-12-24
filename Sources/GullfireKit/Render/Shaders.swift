/// Metal shader source, from the verified spike. It is compiled at start with
/// `makeLibrary(source:)`, so no build step is needed.
///
/// The solid vertex buffer is `packed_float3`: `solids.bin` is 12 bytes per vertex.
/// Reading it as a 16-byte `float3` gives garbage that still half-looks like a city.
public enum Shaders {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct U { float4x4 vp; float2 viewport; float widthPx; float bias; float4 color; float fadeDist; float cutoff; float3 eye; };
    struct Seg { packed_float3 a; packed_float3 b; };
    struct SolidOut { float4 pos [[position]]; };
    vertex SolidOut solidV(uint vid [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant U &u [[buffer(1)]]) {
        SolidOut o; o.pos = u.vp * float4(float3(p[vid]), 1); return o;
    }
    fragment void solidF() {}
    struct LineOut { float4 pos [[position]]; float across; float dist; float3 world; };
    vertex LineOut lineV(uint vid [[vertex_id]], uint iid [[instance_id]], const device Seg *s [[buffer(0)]], constant U &u [[buffer(1)]]) {
        // A triangle strip of 4 corners: the same two triangles as 6 listed vertices, with a third less vertex output.
        const float2 corner[4] = { {0,-1},{1,-1},{0,1},{1,1} };
        float4 A = u.vp * float4(float3(s[iid].a), 1), B = u.vp * float4(float3(s[iid].b), 1);
        LineOut o; o.across = 0; o.dist = 0; o.world = float3(0);
        const float nearW = 0.5;
        if (A.w < nearW && B.w < nearW) { o.pos = float4(2, 2, 2, 1); return o; }
        if (A.w < nearW) A = mix(A, B, (nearW - A.w) / (B.w - A.w));
        if (B.w < nearW) B = mix(B, A, (nearW - B.w) / (A.w - B.w));
        float2 hv = 0.5 * u.viewport;
        float2 sa = A.xy / A.w * hv, sb = B.xy / B.w * hv;
        float2 d = sb - sa; float len = length(d);
        float2 dir = len > 1e-5 ? d / len : float2(1, 0);
        float2 n = float2(-dir.y, dir.x);
        float halfW = 0.5 * u.widthPx + 1.0;
        float2 c = corner[vid];
        float4 P = c.x > 0.5 ? B : A;
        float2 off = n * c.y * halfW + dir * (c.x > 0.5 ? 0.5 : -0.5) * u.widthPx;
        o.pos = float4(P.xy + off / hv * P.w, P.z * (1.0 + u.bias), P.w);
        o.across = c.y * halfW; o.dist = P.w; o.world = c.x > 0.5 ? float3(s[iid].b) : float3(s[iid].a);
        return o;
    }
    fragment float4 lineF(LineOut i [[stage_in]], constant U &u [[buffer(1)]]) {
        float a = saturate(0.5 * u.widthPx + 0.5 - abs(i.across));
        float fade = u.fadeDist > 0 ? saturate(u.fadeDist / max(i.dist, 1.0)) : 1.0;
        float edge = u.cutoff > 0 ? saturate((u.cutoff - distance(i.world, u.eye)) / (0.2 * u.cutoff)) : 1.0;
        return u.color * a * mix(0.25, 1.0, fade) * edge;
    }
    // The boundary globe (B1): one screen-facing round dot per point, faded by the eye's distance to it in metres
    // (BoundaryGlobe.strength is the same curve). Depth-tested against the solids, so buildings hide it.
    struct GU { float4x4 vp; float2 viewport; float radiusPx; float fadeStart; float4 color; float fadeFull; float nearest; float3 eye; };
    struct PointOut { float4 pos [[position]]; float2 local; float radius; float strength; };
    vertex PointOut pointV(uint vid [[vertex_id]], uint iid [[instance_id]], const device packed_float3 *p [[buffer(0)]], constant GU &u [[buffer(1)]]) {
        const float2 corner[4] = { {-1,-1},{1,-1},{-1,1},{1,1} };
        float3 w = float3(p[iid]);
        float d = distance(w, u.eye);
        float t = saturate((u.fadeStart - d) / (u.fadeStart - u.fadeFull));
        float s = t * t * (3.0 - 2.0 * t);
        PointOut o; o.local = float2(0); o.radius = 0; o.strength = s;
        float4 P = u.vp * float4(w, 1);
        // Fully faded, too near, or behind the near plane: off screen, so it costs no fragments.
        if (s <= 0.0 || d < u.nearest || P.w < 1.0) { o.pos = float4(2, 2, 2, 1); return o; }
        float r = u.radiusPx * (0.6 + 0.8 * s);
        float2 hv = 0.5 * u.viewport;
        float2 off = corner[vid] * (r + 1.0);
        o.pos = float4(P.xy + off / hv * P.w, P.z, P.w);
        o.local = off; o.radius = r;
        return o;
    }
    fragment float4 pointF(PointOut i [[stage_in]], constant GU &u [[buffer(1)]]) {
        float a = saturate(i.radius + 0.5 - length(i.local));
        return u.color * a * i.strength;
    }
    """

    /// Added to `source` only for a terrain package. The dot field (D-0094): one screen-facing round dot per point, in three
    /// sizes by the point's `size`, with no fade. It reuses `GU` and `pointF`; the constants are `TerrainStyle`'s.
    public static let terrainSource = """
    vertex PointOut terrainPointV(uint vid [[vertex_id]], uint iid [[instance_id]], const device float4 *p [[buffer(0)]], constant GU &u [[buffer(1)]]) {
        const float2 corner[4] = { {-1,-1},{1,-1},{-1,1},{1,1} };
        float4 q = p[iid];
        float3 w = q.xyz;
        PointOut o; o.local = float2(0); o.radius = 0; o.strength = 1.0;
        float4 P = u.vp * float4(w, 1);
        // fadeStart carries the draw distance (0 for none): a dot past it is not drawn, as its ground tile is not.
        float d = distance(w, u.eye);
        if (d < u.nearest || (u.fadeStart > 0.0 && d > u.fadeStart) || P.w < 1.0) { o.pos = float4(2, 2, 2, 1); return o; }
        // radiusPx is half the standard line width: a diameter of 1x.
        float m = q.w < \(TerrainStyle.dotSmallBelow) ? \(TerrainStyle.dotSmallDiameter) : (q.w < \(TerrainStyle.dotMediumBelow) ? \(TerrainStyle.dotMediumDiameter) : \(TerrainStyle.dotLargeDiameter));
        float r = u.radiusPx * m;
        float2 hv = 0.5 * u.viewport;
        float2 off = corner[vid] * (r + 1.0);
        o.pos = float4(P.xy + off / hv * P.w, P.z * (1.0 + \(TerrainStyle.dotDepthBias)), P.w);
        o.local = off; o.radius = r;
        return o;
    }
    """
}
