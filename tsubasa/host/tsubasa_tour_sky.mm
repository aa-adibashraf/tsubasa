// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The tour's sky (tsubasa_tour_sky.h). The colours of the day are here; how they're painted is in
// tour/sky.metal, compiled when a tour begins (it's in the library as text).

#import "tsubasa_tour_sky.h"

#import <Metal/Metal.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <dlfcn.h>
#include <simd/simd.h>

#include <algorithm>
#include <cmath>

namespace {

// As sky.metal has it.
struct Sky {
  simd_float4 zenith, middle, horizon;
  simd_float4 lit, shade, rim;
  simd_float4 light;
  simd_float2 size, sun, camera;
  float time, stars, moon, front;
  float rise, back, warp, pad;
};

struct Hour {
  double at;
  uint32_t zenith, middle, horizon, lit, shade, rim, light;
  float stars, back;
  float x, y;     // the sun, or the moon at night: of the width, and of the height from the bottom
  float strength;
};
constexpr Hour kDay[] = {
    {5.0, 0x050820, 0x151B4E, 0x6B4478, 0x4B4684, 0x171A45, 0xE79A8C, 0xF3D9FF, 0.95f, 0.9f, 0.50f, -0.10f, 0.55f},
    {6.2, 0x2C46A6, 0x8A7CCB, 0xFFBE9C, 0xFFE9DC, 0xB792C2, 0xFFF6E0, 0xFFE9C8, 0.05f, 0.6f, 0.62f, 0.27f, 1},
    {8.2, 0x1240AE, 0x3B82E6, 0xB4E1FF, 0xFFFFFF, 0xBFD8F6, 0xFFFFFF, 0xFFF6D8, 0, 0.1f, 0.86f, 0.76f, 1},
    {12.7, 0x0D2F96, 0x2A6CDA, 0x86D0FA, 0xFFFFFF, 0xC4DEF6, 0xFFFFFF, 0xFFFBEA, 0, 0, 0.72f, 1.10f, 1},
    {16.4, 0x1B3D9C, 0x5C80D6, 0xFFD6A2, 0xFFF1DC, 0xBBA9D6, 0xFFF6DA, 0xFFEBC0, 0, 0.45f, 0.80f, 0.62f, 1},
    {18.5, 0x15164F, 0x6E3790, 0xFF8D62, 0xFFBE9E, 0x6C3C86, 0xFFE6B4, 0xFFD9A0, 0.18f, 0.85f, 0.82f, 0.26f, 1},
    {20.4, 0x090C33, 0x2C2468, 0xA04C7C, 0x8A6AA8, 0x2A2158, 0xF0A8A0, 0xFFC9A0, 0.70f, 0.8f, 0.84f, -0.12f, 0},
    {20.6, 0x080B30, 0x282264, 0x94487A, 0x8468A8, 0x282056, 0xE8A6A4, 0xE9EEFF, 0.74f, 0.7f, 0.30f, 0.30f, 0},
    {22.75, 0x040716, 0x0D1540, 0x2C3C7E, 0x6478BE, 0x121A48, 0xC9D6FF, 0xE9EEFF, 1, 0.35f, 0.115f, 0.90f, 1},
    {28.0, 0x050820, 0x151B4E, 0x6B4478, 0x4B4684, 0x171A45, 0xE79A8C, 0xE9EEFF, 0.95f, 0.8f, 0.06f, 1.10f, 0},
    {28.2, 0x070A26, 0x1B2058, 0x7A4C7C, 0x564C88, 0x1C1D4A, 0xE79A8C, 0xFFE9C8, 0.90f, 0.9f, 0.16f, -0.10f, 0},
    {30.2, 0x2C46A6, 0x8A7CCB, 0xFFBE9C, 0xFFE9DC, 0xB792C2, 0xFFF6E0, 0xFFE9C8, 0.05f, 0.6f, 0.15f, 0.29f, 1},
};
bool Night(double h) { return h > 20.5 && h < 28.1; }

simd_float4 Mix(uint32_t a, uint32_t b, float t, float alpha = 1) {
  auto part = [&](int shift) {
    const float x = ((a >> shift) & 255) / 255.0f, y = ((b >> shift) & 255) / 255.0f;
    // Through light, not through the numbers: blue to orange doesn't go by way of grey mud.
    return std::sqrt(x * x + (y * y - x * x) * t);
  };
  return {part(16), part(8), part(0), alpha};
}
Sky At(double hour, NSSize size) {
  size_t i = 0;
  while (i + 2 < std::size(kDay) && kDay[i + 1].at <= hour) ++i;
  const Hour &a = kDay[i], &b = kDay[i + 1];
  const float t = static_cast<float>(std::clamp((hour - a.at) / (b.at - a.at), 0.0, 1.0));
  auto mix = [&](float x, float y) { return x + (y - x) * t; };
  Sky s = {};
  s.zenith = Mix(a.zenith, b.zenith, t);
  s.middle = Mix(a.middle, b.middle, t);
  s.horizon = Mix(a.horizon, b.horizon, t);
  s.lit = Mix(a.lit, b.lit, t);
  s.shade = Mix(a.shade, b.shade, t);
  s.rim = Mix(a.rim, b.rim, t);
  s.light = Mix(a.light, b.light, t, mix(a.strength, b.strength));
  s.stars = mix(a.stars, b.stars);
  s.back = mix(a.back, b.back);
  s.moon = Night(hour) ? 1 : 0;
  s.size = {static_cast<float>(size.width), static_cast<float>(size.height)};
  const float wide = size.height > 0 ? s.size.x / s.size.y : 1.6f;
  s.sun = {mix(a.x, b.x) * wide, mix(a.y, b.y)};
  return s;
}
NSColor* Colour(simd_float4 c) { return [NSColor colorWithSRGBRed:c.x green:c.y blue:c.z alpha:1]; }

NSString* Source() {
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&At), &info)) return nil;
  unsigned long size = 0;
  const uint8_t* data = getsectiondata(static_cast<const mach_header_64*>(info.dli_fbase), "__TSUBASA", "__tour_sky", &size);
  return data ? [[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding] : nil;
}

}  // namespace

@implementation TsubasaTourSky {
  NSSize _size;
  CAGradientLayer* _plain;
  CAMetalLayer *_sky, *_near;
  id<MTLDevice> _device;
  id<MTLCommandQueue> _queue;
  id<MTLRenderPipelineState> _whole, _over;
}

- (instancetype)init {
  if (!(self = [super init])) return nil;
  _hour = 5;
  _plain = [CAGradientLayer layer];
  _plain.startPoint = CGPointMake(0.5, 0);
  _plain.endPoint = CGPointMake(0.5, 1);
  _device = MTLCreateSystemDefaultDevice();
  for (int i = 0; i < 2; ++i) {
    CAMetalLayer* l = [CAMetalLayer layer];
    l.device = _device;
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    l.colorspace = rgb;
    CGColorSpaceRelease(rgb);
    l.opaque = i == 0;
    // A pixel a point, and square ones: the stipple is part of the picture.
    l.contentsScale = 1;
    l.magnificationFilter = kCAFilterNearest;
    l.maximumDrawableCount = 3;
    l.hidden = YES;
    l.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"hidden" : NSNull.null, @"contents" : NSNull.null};
    (i ? _near : _sky) = l;
  }
  _plain.actions = @{@"colors" : NSNull.null, @"bounds" : NSNull.null, @"position" : NSNull.null};
  [_plain addSublayer:_sky];
  NSString* source = _device ? Source() : nil;
  if (source.length) {
    _queue = [_device newCommandQueue];
    // About a fifth of a second, once: the tour is still dark then.
    NSError* error = nil;
    id<MTLLibrary> library = [_device newLibraryWithSource:source options:nil error:&error];
    if (library) {
      MTLRenderPipelineDescriptor* d = [[MTLRenderPipelineDescriptor alloc] init];
      d.vertexFunction = [library newFunctionWithName:@"sky_vertex"];
      d.fragmentFunction = [library newFunctionWithName:@"sky_fragment"];
      d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
      _whole = [_device newRenderPipelineStateWithDescriptor:d error:&error];
      _over = _whole;
    }
    if (!_whole) fprintf(stderr, "tsubasa: the tour's sky: %s\n", error.localizedDescription.UTF8String);
  }
  return self;
}

- (CALayer*)back {
  return _plain;
}
- (CALayer*)front {
  return _near;
}

- (void)setSize:(NSSize)size {
  if (NSEqualSizes(size, _size) || size.width < 8 || size.height < 8) return;
  _size = size;
  const CGRect all = CGRectMake(0, 0, size.width, size.height);
  _plain.frame = all;
  _sky.frame = all;
  _near.frame = all;
  _sky.drawableSize = _near.drawableSize = CGSizeMake(std::round(size.width), std::round(size.height));
}

- (Sky)now:(double)time front:(BOOL)front {
  Sky s = At(_hour, _size);
  s.camera = {static_cast<float>(_camera.x), static_cast<float>(_camera.y)};
  s.rise = static_cast<float>(_rise);
  s.time = static_cast<float>(std::fmod(time, 3600));
  s.front = front ? 1 : 0;
  return s;
}

- (void)paint:(id<MTLTexture>)texture front:(BOOL)front at:(double)time in:(id<MTLCommandBuffer>)buffer {
  MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  Sky s = [self now:time front:front];
  id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
  [e setRenderPipelineState:front ? _over : _whole];
  // The near clouds are only at the foot, unless they're coming up.
  if (front && _rise <= 0.001) {
    const NSUInteger h = texture.height, foot = std::min<NSUInteger>(h, static_cast<NSUInteger>(h * (0.40 + std::max(0.0, _camera.y) * 1.7)));
    [e setScissorRect:MTLScissorRect{0, h - foot, texture.width, foot}];
  }
  [e setFragmentBytes:&s length:sizeof s atIndex:0];
  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [e endEncoding];
}

- (void)drawAt:(double)time {
  if (_size.width < 8) return;
  if (!_whole) {
    const Sky s = At(_hour, _size);
    _plain.colors = @[ (id)Colour(s.zenith).CGColor, (id)Colour(s.middle).CGColor, (id)Colour(s.horizon).CGColor ];
    _plain.locations = @[ @0, @0.55, @1 ];
    return;
  }
  id<CAMetalDrawable> a = [_sky nextDrawable], b = [_near nextDrawable];
  if (!a || !b) return;
  id<MTLCommandBuffer> buffer = [_queue commandBuffer];
  [self paint:a.texture front:NO at:time in:buffer];
  [self paint:b.texture front:YES at:time in:buffer];
  [buffer presentDrawable:a];
  [buffer presentDrawable:b];
  [buffer commit];
  _sky.hidden = _near.hidden = NO;
}

- (CGImageRef)pictureOfFront:(BOOL)front at:(double)time {
  if (!_whole || _size.width < 8) return nullptr;
  const NSUInteger w = static_cast<NSUInteger>(_size.width), h = static_cast<NSUInteger>(_size.height);
  MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
  d.usage = MTLTextureUsageRenderTarget;
  d.storageMode = MTLStorageModeShared;
  id<MTLTexture> t = [_device newTextureWithDescriptor:d];
  id<MTLCommandBuffer> buffer = [_queue commandBuffer];
  [self paint:t front:front at:time in:buffer];
  [buffer commit];
  [buffer waitUntilCompleted];
  if (getenv("TSUBASA_TOUR_GPU")) fprintf(stderr, "tsubasa: tour sky %s %.2f ms\n", front ? "front" : "back", (buffer.GPUEndTime - buffer.GPUStartTime) * 1000);
  NSMutableData* bytes = [NSMutableData dataWithLength:w * h * 4];
  [t getBytes:bytes.mutableBytes bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
  CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes);
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, rgb, static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Little), from, nullptr, false, kCGRenderingIntentDefault);
  CGColorSpaceRelease(rgb);
  CGDataProviderRelease(from);
  return image;
}
@end
