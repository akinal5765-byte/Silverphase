#include <metal_stdlib>
using namespace metal;
// Linked from the unchanged desktop Shaders.metal in SilverphaseUI.metallib.
float3 developPaper(float3 printed, float t);
struct MobileDevelopVertex { float4 position [[position]]; float2 uv; };
vertex MobileDevelopVertex mobileDevelopVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return {float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p};
}
fragment float4 mobileDevelopFragment(MobileDevelopVertex in [[stage_in]],
    texture2d<float> printed [[texture(0)]], texture2d<float> negative [[texture(1)]],
    constant float &progress [[buffer(0)]], constant uint &scanStyle [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 film = negative.sample(s, in.uv).rgb;
    float3 paper = printed.sample(s, in.uv).rgb;
    if (progress <= 0) return float4(film, 1);
    if (progress >= 1) return float4(paper, 1);
    if (scanStyle != 0) return float4(mix(film, paper, smoothstep(0.0, 1.0, progress)), 1);
    float t = saturate((progress - 0.10) / 0.90);
    return float4(mix(film, developPaper(paper, t), smoothstep(0.0, 0.10, progress)), 1);
}
#ifdef SILVERPHASE_LOCKED_CAMERA
fragment float4 lockedCameraDevelopFragment(MobileDevelopVertex in [[stage_in]],
    texture2d<float> printed [[texture(0)]], constant float &progress [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 paper = printed.sample(s, in.uv).rgb;
    float3 developed = progress >= 1.0 ? paper : developPaper(paper, progress);
    float3 linear = select(pow(max(developed, 0.0f), 1.8f),
                           developed / 16.0f, developed < 1.0f / 32.0f);
    // Linear ROMM RGB (D50) to linear sRGB (D65), with Bradford adaptation.
    return float4(dot(linear, float3(2.034076, -0.727334, -0.306743)),
                  dot(linear, float3(-0.228814, 1.231731, -0.002917)),
                  dot(linear, float3(-0.008570, -0.153287, 1.161857)), 1);
}
#endif
// The normal editing canvas, including its reveal, uses the system's
// display transform on tagged ProPhoto values, not the P3 export transform.
kernel void mobilePresentWorking(texture2d<float, access::read> src [[texture(0)]],
                                 texture2d<float, access::write> dst [[texture(1)]],
                                 uint2 p [[thread_position_in_grid]]) {
    if (p.x < dst.get_width() && p.y < dst.get_height()) dst.write(src.read(p), p);
}
// Same texel-centred Cineon lookup as desktop Shaders.metal's layer2.
kernel void mobileCineonView(texture2d<float, access::read> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             texture3d<float> lut [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    float n = float(lut.get_width());
    float3 c = lut.sample(s, (clamp(src.read(gid).rgb, 0.0f, 1.0f) * (n - 1.0f) + 0.5f) / n).rgb;
    dst.write(float4(c, 1), gid);
}

// Input is scene-linear ProPhoto from the shared CI decode; the shaper
// preserves exposure above SDR white. Cube values are encoded Display P3.
kernel void mobileCameraFastLook(device const float4 *input [[buffer(0)]],
    constant float2 &domain [[buffer(1)]],
    texture2d<float, access::write> output [[texture(0)]],
    texture3d<float> cube [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= output.get_width() || p.y >= output.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    float n = float(cube.get_width());
    float3 linear = max(input[p.y * output.get_width() + p.x].rgb, 0.0f);
    float3 coordinate = clamp(log2(1.0f + linear / domain.x) / domain.y, 0.0f, 1.0f);
    output.write(float4(cube.sample(s, (coordinate * (n - 1) + 0.5f) / n).rgb, 1), p);
}
