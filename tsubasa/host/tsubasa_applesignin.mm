// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Sign in with Apple's veil: while macOS's sheet is up over a page (the browser's
// chrome/browser/tsubasa/apple_signin.mm), the whole page turns to liquid under it. A picture of
// the page, through a Metal shader: one soft wave goes out from the click, bending the page and
// parting its colours at its edge; the page sinks a little, flows slowly, blurs and takes the
// space's colour. Signed in: a second wave, and it settles back into the live page. Cancelled: it settles.

#import "tsubasa_views.h"

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <dlfcn.h>

#include <algorithm>
#include <atomic>
#include <cmath>

namespace {

NSString* const kShader = @R"MSL(
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
  float2 click;   // where the wave starts (uv)
  float aspect;   // width / height
  float t;        // seconds since the click
  float level;    // 0..1: how far under the page is
  float shock;    // seconds since signed in (< 0: not yet)
  float2 texel;   // one pixel, in uv
  float4 tint;    // the space's colour; a: the veil's opacity
};

struct Out {
  float4 position [[position]];
  float2 uv;
};

vertex Out veil_vertex(uint id [[vertex_id]]) {
  const float2 p = float2((id << 1) & 2, id & 2);
  Out o;
  o.position = float4(p * 2 - 1, 0, 1);
  o.uv = float2(p.x, 1 - p.y);
  return o;
}

static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float noise(float2 p) {
  const float2 i = floor(p);
  float2 f = fract(p);
  f = f * f * (3 - 2 * f);
  return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

// Two octaves of flowing noise: the liquid.
static float2 flow(float2 q, float t) {
  float2 w = float2(noise(q + float2(0, t * 0.16)), noise(q + float2(5.2, -t * 0.13))) - 0.5;
  w += 0.35 * (float2(noise(q * 1.7 + float2(t * 0.2, 1.7)), noise(q * 1.7 + float2(8.3, t * 0.18))) - 0.5);
  return w;
}

// A wavefront at radius `front`: a narrow band.
static float band(float r, float front, float width) {
  const float x = (r - front) / width;
  return exp(-x * x);
}

fragment float4 veil_fragment(Out in [[stage_in]], texture2d<float> page [[texture(0)]],
                              constant Uniforms& u [[buffer(0)]]) {
  constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
  const float2 scale = float2(u.aspect, 1);
  const float2 uv = in.uv;
  const float2 d = (uv - u.click) * scale;
  const float r = length(d);
  const float2 dir = r > 1e-4 ? d / r : float2(0);
  const float L = u.level;

  // The shockwave from the click (fading as it goes), and the second one when signed in.
  // (the impact builds over its first moment rather than flashing at the click)
  const float wave = band(r, u.t * 1.25, 0.12) * exp(-u.t * 1.3) * smoothstep(0.0, 0.2, u.t);
  const float shock = u.shock >= 0 ? band(r, u.shock * 1.6, 0.12) * exp(-u.shock * 2.0) : 0;

  // The whole page: it sinks (a slight zoom towards the click) and flows.
  const float2 liquid = flow(uv * scale * 1.8, u.t) * 0.016 * L;
  float2 p = u.click + (uv - u.click) * (1 - 0.03 * L);
  p += (dir * (wave * 0.035 + shock * 0.03) + liquid) / scale;

  // Colours part where the page bends most.
  const float split = wave * 0.008 + shock * 0.007 + 0.002 * L;
  const float2 ca = dir / scale * split;

  // Blur: the page's smaller copies, plus a ring of taps that widens as it sinks.
  const float lod = L * 3.2;
  const float spread = L * 10;
  float3 c = 0;
  if (L < 0.02 && wave < 0.004 && shock < 0.004) {
    c = page.sample(s, p, level(lod)).rgb;  // nothing to blur or part: one read
  } else {
    for (int i = 0; i < 6; ++i) {
      const float a = float(i) * 1.0472 + 0.3;
      const float2 o = float2(cos(a), sin(a)) * u.texel * spread;
      c.r += page.sample(s, p + o + ca, level(lod)).r;
      c.g += page.sample(s, p + o, level(lod)).g;
      c.b += page.sample(s, p + o - ca, level(lod)).b;
    }
    c /= 6;
  }

  // The space's colour: the page takes it on, darker towards the edges; light rides the waves.
  const float3 tint = u.tint.rgb;
  const float lum = dot(c, float3(0.299, 0.587, 0.114));
  c = mix(c, mix(tint * 0.25, tint * 1.1, lum) + c * 0.25, L * 0.62);
  const float edge = smoothstep(0.35, 1.25, length((uv - 0.5) * scale));
  c *= 1 - 0.32 * L * edge;
  c += mix(tint, float3(1), 0.45) * (wave * 0.22 + shock * 0.3);
  // Fine grain, as on frosted glass (still: it doesn't fizz).
  c += (hash(floor(uv / u.texel)) - 0.5) * 0.03 * L;
  // The veil's own opacity (it fades into the live page at the end): premultiplied.
  const float alpha = u.tint.a;
  return float4(c * alpha, alpha);
}
)MSL";

// Metal only when a sign-in needs it (it isn't otherwise in the browser process): its classes by
// name, its one function looked up.
id<MTLDevice> LoadDevice() {
  static void* metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY);
  using Create = id<MTLDevice> (*)();
  static Create create = metal ? reinterpret_cast<Create>(dlsym(metal, "MTLCreateSystemDefaultDevice")) : nullptr;
  return create ? create() : nil;
}

template <typename T>
T* New(NSString* name) {
  return [[NSClassFromString(name) alloc] init];
}

struct Uniforms {
  float click[2];
  float aspect;
  float t;
  float level;
  float shock;
  float texel[2];
  float tint[4];
};

float Smooth(float a, float b, float x) {
  const float t = std::clamp((x - a) / (b - a), 0.0f, 1.0f);
  return t * t * (3 - 2 * t);
}

}  // namespace

// The veil draws on a thread of its own: the browser's main thread is busy while a sign-in
// starts (the navigation, the WebKit view, the sheet), and frames drawn there would wait.
@implementation TsubasaAppleVeil {
  NSColor* _colour;
  CAMetalLayer* _metal;
  id<MTLDevice> _device;
  id<MTLCommandQueue> _queue;
  id<MTLRenderPipelineState> _pipeline;
  id<MTLTexture> _page;
  CADisplayLink* _link;
  NSThread* _thread;
  float _tint[3];
  float _clickUV[2];
  CFTimeInterval _start;
  BOOL _calm;  // reduced motion: a plain fade to blurred and back
  // Shared with the drawing thread.
  std::atomic<double> _ended;  // 0 while the sheet is up
  std::atomic<bool> _signedIn;
  std::atomic<bool> _running;
  std::atomic<bool> _done;
  std::atomic<double> _width, _height, _scale;
}

- (instancetype)initWithFrame:(NSRect)frame colour:(NSColor*)colour {
  if ((self = [super initWithFrame:frame])) {
    _colour = [colour colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.systemBlueColor;
    _tint[0] = static_cast<float>(_colour.redComponent);
    _tint[1] = static_cast<float>(_colour.greenComponent);
    _tint[2] = static_cast<float>(_colour.blueComponent);
    _ended = 0;
    _signedIn = false;
    _running = false;
    _done = false;
    _width = frame.size.width;
    _height = frame.size.height;
    _scale = 2;
    self.wantsLayer = YES;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  return self;
}

- (CALayer*)makeBackingLayer {
  _metal = [CAMetalLayer layer];
  _metal.opaque = NO;
  _metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
  _metal.framebufferOnly = YES;
  _metal.presentsWithTransaction = NO;
  return _metal;
}

- (BOOL)isFlipped {
  return YES;
}

// The sheet sits over it: the page under it takes no clicks meanwhile.
- (NSView*)hitTest:(NSPoint)point {
  return NSPointInRect([self convertPoint:point fromView:self.superview], self.bounds) ? self : nil;
}

- (void)mouseDown:(NSEvent*)event {
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  _width = size.width;
  _height = size.height;
}

- (void)viewDidChangeBackingProperties {
  [super viewDidChangeBackingProperties];
  if (self.window) _scale = self.window.backingScaleFactor;
}

// The picture, with its smaller copies (the blur reads them): made off the main thread.
+ (id<MTLTexture>)textureFrom:(CGImageRef)cg device:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue {
  const size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
  if (!w || !h) return nil;
  MTLTextureDescriptor* td = New<MTLTextureDescriptor>(@"MTLTextureDescriptor");
  td.textureType = MTLTextureType2D;
  td.pixelFormat = MTLPixelFormatBGRA8Unorm;
  td.width = w;
  td.height = h;
  td.mipmapLevelCount = static_cast<NSUInteger>(std::floor(std::log2(static_cast<double>(std::max(w, h))))) + 1;
  td.usage = MTLTextureUsageShaderRead;
  id<MTLTexture> texture = [device newTextureWithDescriptor:td];
  NSMutableData* pixels = [NSMutableData dataWithLength:w * h * 4];
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(
      pixels.mutableBytes, w, h, 8, w * 4, space,
      static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Little));
  CGColorSpaceRelease(space);
  if (!ctx) return nil;
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
  CGContextRelease(ctx);
  [texture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:pixels.bytes bytesPerRow:w * 4];
  id<MTLCommandBuffer> cb = [queue commandBuffer];
  id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
  [blit generateMipmapsForTexture:texture];
  [blit endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  return texture;
}

- (void)beginFrom:(NSPoint)point page:(NSImage*)page {
  _device = LoadDevice();
  CGImageRef cg = [page CGImageForProposedRect:nil context:nil hints:nil];
  if (!_device || !cg) {
    [self removeFromSuperview];
    return;
  }
  _queue = [_device newCommandQueue];
  _calm = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  const NSRect b = self.bounds;
  const NSPoint click = NSPointInRect(point, b) ? point : NSMakePoint(NSMidX(b), NSMidY(b));
  _clickUV[0] = static_cast<float>((click.x - NSMinX(b)) / std::max<CGFloat>(1, b.size.width));
  _clickUV[1] = static_cast<float>((click.y - NSMinY(b)) / std::max<CGFloat>(1, b.size.height));
  _scale = self.window.backingScaleFactor ?: 2;
  _metal.device = _device;
  CGImageRetain(cg);
  id<MTLDevice> device = _device;
  id<MTLCommandQueue> queue = _queue;
  __weak TsubasaAppleVeil* weakSelf = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    NSError* error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:kShader options:nil error:&error];
    id<MTLRenderPipelineState> pipeline = nil;
    if (library) {
      MTLRenderPipelineDescriptor* pd = New<MTLRenderPipelineDescriptor>(@"MTLRenderPipelineDescriptor");
      pd.vertexFunction = [library newFunctionWithName:@"veil_vertex"];
      pd.fragmentFunction = [library newFunctionWithName:@"veil_fragment"];
      pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
      pipeline = [device newRenderPipelineStateWithDescriptor:pd error:&error];
    }
    if (!pipeline) NSLog(@"tsubasa: Apple sign-in veil: %@", error);
    id<MTLTexture> texture = pipeline ? [TsubasaAppleVeil textureFrom:cg device:device queue:queue] : nil;
    CGImageRelease(cg);
    dispatch_async(dispatch_get_main_queue(), ^{
      TsubasaAppleVeil* me = weakSelf;
      if (!me) return;
      if (!texture || me->_done) {
        [me removeFromSuperview];
        return;
      }
      me->_pipeline = pipeline;
      me->_page = texture;
      [me startDrawing];
    });
  });
}

- (void)startDrawing {
  _start = CACurrentMediaTime();
  _running = true;
  [self render];  // the first frame is the page itself: the swap doesn't show
  _link = [self displayLinkWithTarget:self selector:@selector(tick:)];
  _thread = [[NSThread alloc] initWithTarget:self selector:@selector(drawingThread:) object:_link];
  _thread.name = @"Tsubasa Apple sign-in veil";
  _thread.qualityOfService = NSQualityOfServiceUserInteractive;
  [_thread start];
}

- (void)drawingThread:(CADisplayLink*)link {
  @autoreleasepool {
    NSRunLoop* loop = NSRunLoop.currentRunLoop;
    [link addToRunLoop:loop forMode:NSDefaultRunLoopMode];
    while (_running) {
      @autoreleasepool {
        [loop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
      }
    }
    [link invalidate];
  }
}

- (void)tick:(CADisplayLink*)link {
  if (_running) [self render];
}

// On the drawing thread (the first frame on the main thread): reads only what it's handed.
- (void)render {
  const double width = _width, height = _height, scale = _scale;
  if (width < 2 || height < 2 || !_pipeline) return;
  const CGSize size = CGSizeMake(round(width * scale), round(height * scale));
  if (!CGSizeEqualToSize(_metal.drawableSize, size)) {
    _metal.drawableSize = size;
  }
  const CFTimeInterval now = CACurrentMediaTime();
  const double ended = _ended;
  const bool signedIn = _signedIn;
  const float t = static_cast<float>(now - _start);
  const float te = ended > 0 ? static_cast<float>(now - ended) : -1;
  // Under it within a moment of the click; out again as it ends (slower after a sign-in: the
  // second wave plays out first).
  float level = _calm ? Smooth(0, 0.3f, t) : Smooth(0.0f, 0.9f, t);
  float alpha = 1;
  if (te >= 0) {
    const float out = signedIn && !_calm ? 0.75f : 0.4f;
    level *= 1 - Smooth(signedIn ? 0.15f : 0, out, te);
    alpha = 1 - Smooth(out * 0.55f, out, te);
    if (te > out) {
      [self finishDrawing];
      return;
    }
  }

  Uniforms u{};
  u.click[0] = _clickUV[0];
  u.click[1] = _clickUV[1];
  u.aspect = static_cast<float>(width / height);
  u.t = _calm ? 100 : t;  // reduced motion: the wave has long gone
  u.level = level;
  u.shock = signedIn && te >= 0 && !_calm ? te : -1;
  u.texel[0] = 1.0f / static_cast<float>(size.width);
  u.texel[1] = 1.0f / static_cast<float>(size.height);
  u.tint[0] = _tint[0];
  u.tint[1] = _tint[1];
  u.tint[2] = _tint[2];
  u.tint[3] = alpha;

  id<CAMetalDrawable> drawable = [_metal nextDrawable];
  if (!drawable) return;
  MTLRenderPassDescriptor* pass = New<MTLRenderPassDescriptor>(@"MTLRenderPassDescriptor");
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLCommandBuffer> cb = [_queue commandBuffer];
  id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
  [enc setRenderPipelineState:_pipeline];
  [enc setFragmentTexture:_page atIndex:0];
  [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
  [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [enc endEncoding];
  [cb presentDrawable:drawable];
  [cb commit];
}

- (void)finishDrawing {
  if (_done.exchange(true)) return;
  _running = false;
  __weak TsubasaAppleVeil* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weakSelf removeFromSuperview];
  });
}

- (void)endSignedIn:(BOOL)signedIn {
  if (!_running) {
    // Still preparing (or never started): nothing has shown yet.
    _done = true;
    [self removeFromSuperview];
    return;
  }
  if (_ended > 0) return;
  _signedIn = signedIn;
  _ended = CACurrentMediaTime();
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (!self.window) {
    _running = false;
    _done = true;
  } else {
    _scale = self.window.backingScaleFactor;
  }
}

@end
