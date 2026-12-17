//
//  Shaders.metal
//
//  Created by Andy Grundman.
//  Ported to VoidLink by Acaki.
//  Copyright (c) 2025 Moonlight Stream. All rights reserved.
//

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct Vertex
{
    float4 position [[ position ]];
    float2 texCoords;
};

struct CscParams
{
    float3 matrix[3];
    float3 offsets;
};

struct SpatialFillParams
{
    float warpStrength;
    float sharpenStrength;
    float invWidth;
    float invHeight;
};

constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);

inline float2 applySpatialFill(float2 uv, float warpStrength)
{
    if (warpStrength <= 0.001f) return uv;
    float d = uv.x * 2.0f - 1.0f;
    float ad = abs(d);
    // Center stays near 1:1 (du'/du < 1 near center); outer edges smoothly compress 16:9 to fit 1.42:1/4:3 with zero HUD crop.
    float warped = sign(d) * mix(ad, pow(ad, 1.35f), warpStrength);
    return float2(clamp(warped * 0.5f + 0.5f, 0.0f, 1.0f), uv.y);
}

inline float sampleLumaCAS(texture2d<float> lum, float2 uv, constant SpatialFillParams &p)
{
    float c = lum.sample(s, uv).r;
    if (p.sharpenStrength <= 0.001f) return c;
    float n = lum.sample(s, uv + float2(0.0f, -p.invHeight)).r;
    float b = lum.sample(s, uv + float2(0.0f,  p.invHeight)).r;
    float w = lum.sample(s, uv + float2(-p.invWidth, 0.0f)).r;
    float e = lum.sample(s, uv + float2( p.invWidth, 0.0f)).r;
    float mn = min(c, min(min(n, b), min(w, e)));
    float mx = max(c, max(max(n, b), max(w, e)));
    // Contrast-adaptive weight: prevents ringing on hard edges while crisping upscaled detail
    float amp = clamp(min(mn, 1.0f - mx) / max(mx, 1e-4f), 0.0f, 1.0f);
    float weight = -p.sharpenStrength * 0.25f * sqrt(amp);
    return clamp((c + (n + b + w + e) * weight) / (1.0f + 4.0f * weight), 0.0f, 1.0f);
}

vertex Vertex vs_draw(constant Vertex *vertices [[ buffer(0) ]], uint id [[ vertex_id ]])
{
    return vertices[id];
}

fragment float4 ps_draw_biplanar_8bit(Vertex v [[ stage_in ]],
                                     constant CscParams &cscParams [[ buffer(0) ]],
                                     constant SpatialFillParams &sfParams [[ buffer(2) ]],
                                     texture2d<float> luminancePlane [[ texture(0) ]],
                                     texture2d<float> chrominancePlane [[ texture(1) ]])
{
    float2 uv = applySpatialFill(v.texCoords, sfParams.warpStrength);
    float3 yuv = float3(sampleLumaCAS(luminancePlane, uv, sfParams),
                        chrominancePlane.sample(s, uv).rg);
    yuv -= cscParams.offsets;

    float3 rgb;
    rgb.r = dot(yuv, cscParams.matrix[0]);
    rgb.g = dot(yuv, cscParams.matrix[1]);
    rgb.b = dot(yuv, cscParams.matrix[2]);
    return float4(rgb, 1.0f);
}

fragment float4 ps_draw_triplanar_8bit(Vertex v [[ stage_in ]],
                                      constant CscParams &cscParams [[ buffer(0) ]],
                                      constant SpatialFillParams &sfParams [[ buffer(2) ]],
                                      texture2d<float> luminancePlane [[ texture(0) ]],
                                      texture2d<float> chrominancePlaneU [[ texture(1) ]],
                                      texture2d<float> chrominancePlaneV [[ texture(2) ]])
{
    float2 uv = applySpatialFill(v.texCoords, sfParams.warpStrength);
    float3 yuv = float3(sampleLumaCAS(luminancePlane, uv, sfParams),
                        chrominancePlaneU.sample(s, uv).r,
                        chrominancePlaneV.sample(s, uv).r);
    yuv -= cscParams.offsets;

    float3 rgb;
    rgb.r = dot(yuv, cscParams.matrix[0]);
    rgb.g = dot(yuv, cscParams.matrix[1]);
    rgb.b = dot(yuv, cscParams.matrix[2]);
    return float4(rgb, 1.0f);
}

fragment float4 ps_draw_biplanar_10bit(Vertex v [[ stage_in ]],
                                      constant CscParams &cscParams [[ buffer(0) ]],
                                      constant SpatialFillParams &sfParams [[ buffer(2) ]],
                                      texture2d<float> luminancePlane [[ texture(0) ]],
                                      texture2d<float> chrominancePlane [[ texture(1) ]])
{
    float2 uv = applySpatialFill(v.texCoords, sfParams.warpStrength);
    // 1. Sample the textures to get the normalized float value from the GPU hardware.
    float3 yuv_hardware_normalized = float3(sampleLumaCAS(luminancePlane, uv, sfParams),
                                          chrominancePlane.sample(s, uv).rg);

    // 2. Reverse the normalization to get back to the approximate 10-bit integer value.
    // This reverses the server's (v_10bit << 6) and the hardware's (/ 65535.0) operations.
    float y_10bit = (yuv_hardware_normalized.r * 65535.0) / 64.0;
    float2 uv_10bit = (yuv_hardware_normalized.gb * 65535.0) / 64.0;

    // 3. Re-normalize the 10-bit value using the correct 1023.0 divisor that the CSC constants expect.
    float3 yuv_corrected;
    yuv_corrected.r = y_10bit / 1023.0;
    yuv_corrected.gb = uv_10bit / 1023.0;

    // 4. Use this perfectly scaled YUV value with the original CSC parameters.
    yuv_corrected -= cscParams.offsets;

    // 5. Perform the final color space conversion.
    float3 rgb;
    rgb.r = dot(yuv_corrected, cscParams.matrix[0]);
    rgb.g = dot(yuv_corrected, cscParams.matrix[1]);
    rgb.b = dot(yuv_corrected, cscParams.matrix[2]);
    return float4(rgb, 1.0f);
}

fragment float4 ps_draw_triplanar_10bit(Vertex v [[ stage_in ]],
                                       constant CscParams &cscParams [[ buffer(0) ]],
                                       constant SpatialFillParams &sfParams [[ buffer(2) ]],
                                       texture2d<float> luminancePlane [[ texture(0) ]],
                                       texture2d<float> chrominancePlaneU [[ texture(1) ]],
                                       texture2d<float> chrominancePlaneV [[ texture(2) ]])
{
    float2 uv = applySpatialFill(v.texCoords, sfParams.warpStrength);
    // 1. Sample the textures to get the normalized float value from the GPU hardware.
    float y_hardware_normalized = sampleLumaCAS(luminancePlane, uv, sfParams);
    float u_hardware_normalized = chrominancePlaneU.sample(s, uv).r;
    float v_hardware_normalized = chrominancePlaneV.sample(s, uv).r;

    // 2. Reverse the normalization to get back to the approximate 10-bit integer value.
    // This reverses the server's (v_10bit << 6) and the hardware's (/ 65535.0) operations.
    float y_10bit = (y_hardware_normalized * 65535.0) / 64.0;
    float u_10bit = (u_hardware_normalized * 65535.0) / 64.0;
    float v_10bit = (v_hardware_normalized * 65535.0) / 64.0;

    // 3. Re-normalize the 10-bit value using the correct 1023.0 divisor that the CSC constants expect.
    float3 yuv_corrected;
    yuv_corrected.r = y_10bit / 1023.0;
    yuv_corrected.g = u_10bit / 1023.0;
    yuv_corrected.b = v_10bit / 1023.0;

    // 4. Use this perfectly scaled YUV value with the original CSC parameters.
    yuv_corrected -= cscParams.offsets;

    // 5. Perform the final color space conversion.
    float3 rgb;
    rgb.r = dot(yuv_corrected, cscParams.matrix[0]);
    rgb.g = dot(yuv_corrected, cscParams.matrix[1]);
    rgb.b = dot(yuv_corrected, cscParams.matrix[2]);
    return float4(rgb, 1.0f);
}

// Shader for packed BGRA format (no color space conversion needed)
fragment float4 ps_draw_bgra(Vertex v [[ stage_in ]],
                             constant SpatialFillParams &sfParams [[ buffer(2) ]],
                             texture2d<float> bgraTexture [[ texture(0) ]])
{
    float2 uv = applySpatialFill(v.texCoords, sfParams.warpStrength);
    return bgraTexture.sample(s, uv);
}
