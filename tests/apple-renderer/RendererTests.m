#import "TGAnimation.h"
#import "TGBitmapFont.h"
#import "TGDebugHud.h"
#import "TGMetalContext.h"
#import "TGMetalView.h"
#import "TGParticleEmitter.h"
#import "TGPostEffect.h"
#import "TGRope.h"
#import "TGScene.h"
#import "TGSceneRenderer.h"
#import "TGScreenOverlay.h"
#import "TGSkidTrail.h"
#import "TGSprite.h"
#import "TGSpriteBatch.h"
#import "TGTextSprite.h"
#import "TGTextureManager.h"
#import "TGTileLayer.h"
#import "TGTouchController.h"
#import "TGTween.h"
#import <QuartzCore/CAMetalLayer.h>
#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#import <stdatomic.h>

@interface ImageLoader : NSObject <TGSpriteSheetLoader>
@property UIImage *image;
@property int loads;
@end
@implementation ImageLoader
- (UIImage *)loadSpriteSheet:(TGSpriteSheet *)sheet
{
	self.loads++;
	return self.image;
}
@end

// A blocked decoder lets lifecycle/query calls race a real in-flight load.
@interface BlockingImageLoader : ImageLoader
@property dispatch_semaphore_t entered, proceed;
@end
@implementation BlockingImageLoader
- (UIImage *)loadSpriteSheet:(TGSpriteSheet *)sheet
{
 UIImage *image = [super loadSpriteSheet:sheet];
 if (self.loads == 1) {
  dispatch_semaphore_signal(self.entered);
  dispatch_semaphore_wait(self.proceed, DISPATCH_TIME_FOREVER);
 }
 return image;
}
@end

@interface CountingRenderer : TGSceneRenderer
{
  @public
	atomic_uint frames, resets;
}
@end
@implementation CountingRenderer
- (void)resetClock
{
	[super resetClock];
	atomic_fetch_add(&resets, 1);
}
- (BOOL)drawFrame:(CFTimeInterval)time
	commandBuffer:(id<MTLCommandBuffer>)command
		   target:(id<MTLTexture>)target
			 slot:(NSUInteger)slot
{
	BOOL encoded = [super drawFrame:time commandBuffer:command target:target slot:slot];
	if (encoded)
		atomic_fetch_add(&frames, 1);
	return encoded;
}
@end

// Reading x marks entry into motion integration, including its initial snapshot.
@interface MotionReadProbe : TGSprite
@property NSUInteger positionReads;
@end
@implementation MotionReadProbe
- (float)x
{
	self.positionReads++;
	return [super x];
}
@end

// Allocation spy forwards to the actual Metal device; it counts requested GPU
// storage even on Simulator implementations reporting currentAllocatedSize as zero.
@interface RecordingDevice : NSObject
@property id<MTLDevice> realDevice;
@property NSUInteger requestedBytes;
@end
@implementation RecordingDevice
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
	self.requestedBytes += length;
	return [self.realDevice newBufferWithLength:length options:options];
}
@end
@interface BudgetContext : TGMetalContext
@property RecordingDevice *recorder;
@end
@implementation BudgetContext
- (id<MTLDevice>)device
{
	return self.recorder ? (id<MTLDevice>)self.recorder : [super device];
}
@end

@interface TGTouchController (GeometryTests)
- (CGPoint)surfacePoint:(UITouch *)touch inView:(UIView *)view;
- (float)worldSlop;
- (void)updateContentScale:(CGFloat)scale;
@end
@interface FixedTouch : NSObject
@property CGPoint point;
@property NSTimeInterval timestamp;
@end
@implementation FixedTouch
- (instancetype)init
{
	if ((self = [super init])) {
		_point = CGPointMake(10, 15);
	}
	return self;
}
- (CGPoint)locationInView:(UIView *)view
{
	return self.point;
}
@end

// Reproduce a camera update between a touch's world mapping and hit testing.
@interface MovingTouchScene : TGScene
@end
@implementation MovingTouchScene
- (float)screenToWorldX:(float)x
{
	float position = [super screenToWorldX:x];
	self.cameraX += 240;
	return position;
}
@end

// Deterministic scheduling fixture: production tick/renderer/stats remain real;
// only drawable availability and the GPU-owned semaphore are controlled.
@interface EmptyDrawableLayer : CAMetalLayer
@property NSTimeInterval acquisitionDelay;
@end
@implementation EmptyDrawableLayer
- (id<CAMetalDrawable>)nextDrawable
{
	if (self.acquisitionDelay > 0)
		[NSThread sleepForTimeInterval:self.acquisitionDelay];
	return nil;
}
@end
@interface EmptyDrawableView : TGMetalView
@end
@implementation EmptyDrawableView
+ (Class)layerClass
{
	return [EmptyDrawableLayer class];
}
@end
@interface DisplayTick : NSObject
@property CFTimeInterval timestamp, targetTimestamp, duration;
@end
@implementation DisplayTick
@end
@interface TGMetalView (SchedulingTests)
- (CFTimeInterval)presentationTimeForLink:(CADisplayLink *)link;
- (void)tick:(CADisplayLink *)link;
@end
@interface TGSceneRenderer (SchedulingTests)
- (float)stepTimeAt:(CFTimeInterval)time;
@end
static void *NativeIvar(id object, const char *name)
{
	return (uint8_t *)(__bridge void *)object +
		   ivar_getOffset(class_getInstanceVariable([object class], name));
}

// Count display callbacks, including those that return without drawing.
@interface CountingMetalView : TGMetalView
{
  @public
	atomic_uint ticks;
}
@end
@implementation CountingMetalView
- (void)tick:(CADisplayLink *)link
{
	atomic_fetch_add(&ticks, 1);
	[super tick:link];
}
@end

@interface GeometryProbe : TGSprite
@property (nonatomic) int widths, heights, opacities;
@end
@implementation GeometryProbe
- (float)drawWidth { _widths++; return [super drawWidth]; }
- (float)drawHeight { _heights++; return [super drawHeight]; }
- (float)effectiveOpacity { _opacities++; return [super effectiveOpacity]; }
@end

@interface RendererTests : XCTestCase
@end
@implementation RendererTests
{
	TGMetalContext *_context;
	TGTextureManager *_textures;
	TGSpriteBatch *_batch;
	TGScreenOverlay *_overlay;
	id<MTLCommandQueue> _queue;
	id<MTLTexture> _target;
	id<MTLCommandBuffer> _command;
	id<MTLRenderCommandEncoder> _encoder;
	NSData *_pixels;
}
- (void)setUp
{
	_context = [TGMetalContext sharedContext];
	XCTAssertNotNil(_context);
	_textures = [[TGTextureManager alloc] initWithContext:_context];
	_batch = [[TGSpriteBatch alloc] initWithContext:_context];
	_overlay = [TGScreenOverlay new];
	[_overlay surfaceChangedWithWidth:64 height:64];
	_queue = [_context.device newCommandQueue];
	MTLTextureDescriptor *desc =
		[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
														   width:64
														  height:64
													   mipmapped:NO];
	desc.usage = MTLTextureUsageRenderTarget;
	desc.storageMode = MTLStorageModeShared;
	_target = [_context.device newTextureWithDescriptor:desc];
}
- (void)begin
{
	_command = [_queue commandBuffer];
	[_batch beginFrameWithEncoder:nil slot:0];
	[_batch buildGlowMasksWithCommandBuffer:_command];
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = _target;
	pass.colorAttachments[0].loadAction = MTLLoadActionClear;
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	pass.colorAttachments[0].clearColor = MTLClearColorMake(.2, .4, .6, 1);
	_encoder = [_command renderCommandEncoderWithDescriptor:pass];
	[_batch setRenderEncoder:_encoder];
	[_batch begin:_overlay.projection
		screenProjection:_overlay.projection
				 originX:0
				 originY:0
			 screenScale:1
				 travelX:0
				 travelY:0];
}
- (void)finish
{
	[_batch end];
	[_encoder endEncoding];
	[_batch setRenderEncoder:nil];
	[_command commit];
	[_command waitUntilCompleted];
	XCTAssertEqual(_command.status, MTLCommandBufferStatusCompleted, @"%@", _command.error);
	[self readPixels];
}
- (void)readPixels
{
	NSMutableData *pixels = [NSMutableData dataWithLength:64 * 64 * 4];
	[_target getBytes:pixels.mutableBytes
		  bytesPerRow:64 * 4
		   fromRegion:MTLRegionMake2D(0, 0, 64, 64)
		  mipmapLevel:0];
	_pixels = pixels;
	XCTAttachment *attachment = [XCTAttachment attachmentWithData:pixels
											uniformTypeIdentifier:@"public.data"];
	attachment.name = self.name;
	attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
	[self addAttachment:attachment];
}
- (void)pixelX:(int)x y:(int)y r:(int)r g:(int)g b:(int)b
{
	const uint8_t *p = _pixels.bytes;
	int i = (y * 64 + x) * 4;
	XCTAssertEqualWithAccuracy(p[i + 2], r, 2, @"red (%d,%d)", x, y);
	XCTAssertEqualWithAccuracy(p[i + 1], g, 2, @"green (%d,%d)", x, y);
	XCTAssertEqualWithAccuracy(p[i], b, 2, @"blue (%d,%d)", x, y);
}
- (ImageLoader *)loader
{
	// Two asymmetric rows, so flips/orientation and atlas selection are observable.
	const uint8_t pixels[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255};
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGContextRef bitmap = CGBitmapContextCreate((void *)pixels, 2, 2, 8, 8, space,
												kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
	CGImageRef image = CGBitmapContextCreateImage(bitmap);
	ImageLoader *loader = [ImageLoader new];
	loader.image = [UIImage imageWithCGImage:image];
	CGImageRelease(image);
	CGContextRelease(bitmap);
	CGColorSpaceRelease(space);
	return loader;
}
- (TGSpriteSheet *)sheet:(ImageLoader *)loader
{
	TGSpriteSheet *sheet = [[TGSpriteSheet alloc] initWithLoader:loader gridFrameWidth:2 gridFrameHeight:2];
	sheet.smoothing = NO;
	XCTAssertTrue([sheet ensureLoaded:_textures]);
	[_textures track:sheet];
	return sheet;
}
- (void)testSpriteLightMask
{
	TGScene *scene = [TGScene new];
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	[renderer surfaceChangedWithWidth:64 height:64];
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	GeometryProbe *light = [GeometryProbe new], *cover = [GeometryProbe new], *body = [GeometryProbe new];
	for (TGSprite *sprite in @[light, cover, body]) {
		sprite.sheet = sheet;
		sprite.x = sprite.y = 32;
		sprite.scaleX = sprite.scaleY = 32;
		[scene add:sprite];
	}
	body.tintR = body.tintG = body.tintB = 0;
	body.zIndex = 2;
	cover.zIndex = 1;
	cover.blendMode = TGBlendModeLitCover;
	cover.visible = NO;
	light.blendMode = TGBlendModeLight;
	body.blendMode = TGBlendModeLit;
	for (int frame = 0; frame < 7; frame++) {
		if (frame == 1) cover.visible = YES;
		if (frame == 2) {
			cover.visible = NO;
			light.blendMode = TGBlendModeLightAccent;
			body.blendMode = TGBlendModeLitBase;
		}
		if (frame == 3) body.flipY = YES;
		if (frame == 4) {
			body.flipY = NO;
			body.blendMode = TGBlendModeLitBody;
		}
		if (frame == 5) light.visible = NO;
		if (frame == 6) body.blendMode = TGBlendModeNormal;
		for (GeometryProbe *s in @[light, cover, body]) {
			s.widths = s.heights = s.opacities = 0;
		}
		_command = [_queue commandBuffer];
		XCTAssertTrue([renderer drawFrame:1 + frame / 60.0 commandBuffer:_command target:_target slot:0]);
		[_command commit];
		[_command waitUntilCompleted];
		XCTAssertEqual(_command.status, MTLCommandBufferStatusCompleted);
		for (GeometryProbe *s in @[light, cover, body]) {
			XCTAssertEqual(s.widths, s.visible ? 1 : 0);
			XCTAssertEqual(s.heights, s.widths);
			XCTAssertEqual(s.opacities, s.widths);
		}
		[self readPixels];
		// The source texture has red at top left and blue at bottom left.
		[self pixelX:4 y:4 r:frame == 0 || frame == 4 ? 255 : 0 g:0 b:frame == 3 ? 255 : 0];
		[self pixelX:4 y:60 r:0 g:0 b:frame == 0 || frame == 2 || frame == 4 ? 255 : 0];
	}
}
- (void)testLightCullingUsesCurrentCamera
{
	TGScene *scene = [TGScene new];
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	[renderer surfaceChangedWithWidth:64 height:64];
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	TGSprite *light = [TGSprite new], *body = [TGSprite new];
	for (TGSprite *s in @[light, body]) {
		s.sheet = sheet;
		s.x = s.y = 32;
		s.scaleX = s.scaleY = 32;
		s.scrollFactor = 0;
		[scene add:s];
	}
	light.blendMode = TGBlendModeLight;
	body.blendMode = TGBlendModeLit;
	body.tintR = body.tintG = body.tintB = 0;
	body.zIndex = 1;
	for (int i = 0; i < 4; i++) {
		// Parallax, then a wrapped world. Neither may lose light on a jump.
		scene.cameraX = i % 2 ? 256 : 0;
		if (i == 3) {
			light.scrollFactor = body.scrollFactor = 1;
			light.wrapWorldX = body.wrapWorldX = YES;
			scene.worldWrapMinX = 0;
			scene.worldWrapMaxX = 256;
			scene.worldWrapXEnabled = YES;
		}
		_command = [_queue commandBuffer];
		XCTAssertTrue([renderer drawFrame:1 + i / 60.0 commandBuffer:_command target:_target slot:0]);
		[_command commit];
		[_command waitUntilCompleted];
		XCTAssertEqual(_command.status, MTLCommandBufferStatusCompleted);
		[self readPixels];
		[self pixelX:4 y:4 r:255 g:0 b:0];
	}
}

- (void)testLightProjectionExpiresWhenCameraOrVisibilityChanges
{
	TGScene *scene = [TGScene new];
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	[renderer surfaceChangedWithWidth:64 height:64];
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	GeometryProbe *light = [GeometryProbe new];
	light.blendMode = TGBlendModeLight;
	light.x = 288;
	light.y = 32;
	light.sheet = sheet;
	light.scaleX = light.scaleY = 32;
	[scene add:light];
	TGSprite *body = [TGSprite new];
	body.sheet = sheet;
	body.screenFixed = YES;
	body.x = body.y = 32;
	body.scaleX = body.scaleY = 32;
	body.zIndex = 1;
	body.blendMode = TGBlendModeLit;
	body.tintR = body.tintG = body.tintB = 0;
	[scene add:body];
	for (int frame = 0; frame < 6; frame++) {
		// Only the second camera position sees the source.
		scene.cameraX = frame == 0 || frame == 2 ? 0 : 256;
		light.visible = frame != 3;
		light.opacity = frame == 4 ? 0 : 1;
		light.widths = light.heights = light.opacities = 0;
		_command = [_queue commandBuffer];
		XCTAssertTrue([renderer drawFrame:1 + frame / 60.0 commandBuffer:_command target:_target slot:0]);
		[_command commit];
		[_command waitUntilCompleted];
		XCTAssertEqual(_command.status, MTLCommandBufferStatusCompleted);
		XCTAssertEqual(light.widths, frame == 3 || frame == 4 ? 0 : 1);
		XCTAssertEqual(light.heights, light.widths);
		XCTAssertEqual(light.opacities, frame == 3 ? 0 : 1);
		[self readPixels];
		[self pixelX:4 y:4 r:frame == 1 || frame == 5 ? 255 : 0 g:0 b:0];
	}
}

- (void)testTopLeftGeometryAndBlendModes
{
	const int expected[4][3] = {{153, 51, 76}, {179, 102, 153}, {51, 51, 76}, {153, 102, 153}};
	for (int mode = 0; mode < 4; mode++)
	{
		[self begin];
		[_batch setBlendMode:mode];
		TGFrame f = {0, 0, 1, 1, 1, 1};
		[_batch drawFrame:[_textures whiteTexture] frame:f cx:8 cy:8 halfW:8 halfH:8 r:1 g:0 b:0 a:.5];
		[self finish];
		[self pixelX:4 y:4 r:expected[mode][0] g:expected[mode][1] b:expected[mode][2]];
		[self pixelX:4 y:50 r:51 g:102 b:153];
	}
}
- (void)testMultipleFlushesAndHudPassDoNotOverwriteVertices
{
	[self begin];
	TGFrame f = {0, 0, 1, 1, 1, 1};
	for (int i = 0; i < 1001; i++)
		[_batch drawFrame:[_textures whiteTexture] frame:f cx:8 cy:8 halfW:8 halfH:8 r:1 g:0 b:0 a:1];
	[_batch end];
	XCTAssertEqual(_batch.drawCalls, 2);
	// A second begin in the SAME frame (the HUD) must not reset the buffer pool cursor.
	[_batch begin:_overlay.projection
		screenProjection:_overlay.projection
				 originX:0
				 originY:0
			 screenScale:1
				 travelX:0
				 travelY:0];
	[_batch drawFrame:[_textures whiteTexture] frame:f cx:48 cy:48 halfW:8 halfH:8 r:0 g:1 b:0 a:1];
	[self finish];
	[self pixelX:4 y:4 r:255 g:0 b:0];
	[self pixelX:48 y:48 r:0 g:255 b:0];
}
- (void)testTextureOrientationFlipsAndNearestFiltering
{
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	TGSprite *sprite = [TGSprite new];
	sprite.sheet = sheet;
	sprite.x = 16;
	sprite.y = 16;
	sprite.scaleX = 16;
	sprite.scaleY = 16;
	[self begin];
	[_batch draw:sprite];
	[self finish];
	[self pixelX:4 y:4 r:255 g:0 b:0];
	[self pixelX:28 y:4 r:0 g:255 b:0];
	[self pixelX:4 y:28 r:0 g:0 b:255];
	[self pixelX:28 y:28 r:255 g:255 b:0];
	sprite.flipX = YES;
	sprite.flipY = YES;
	[self begin];
	[_batch draw:sprite];
	[self finish];
	[self pixelX:4 y:4 r:255 g:255 b:0];
	[self pixelX:28 y:28 r:255 g:0 b:0];
}
- (void)testUnloadWhileCommandIsEncodedRetainsGpuTextureAndBlocksReload
{
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	TGTextureManager *other = [[TGTextureManager alloc] initWithContext:_context];
	XCTAssertFalse([sheet ensureLoaded:other]);
	XCTAssertEqual(loader.loads, 1);
	[self begin];
	TGFrame f;
	[sheet frame:0 into:&f];
	[_batch drawFrame:[sheet textureResource] frame:f cx:16 cy:16 halfW:16 halfH:16 r:1 g:1 b:1 a:1];
	[_batch end];
	[sheet dispose];
	[_textures deleteDisposed];
	XCTAssertFalse([sheet isReady]);
	XCTAssertFalse([sheet ensureLoaded:other]);
	XCTAssertEqual(loader.loads, 1);
	[self finish];
	[self pixelX:4 y:4 r:255 g:0 b:0];
}
- (void)testSharedSheetSurvivesManagerDeallocation
{
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	TGMetalTexture *resource = [sheet textureResource];
	_textures = nil;
	TGTextureManager *other = [[TGTextureManager alloc] initWithContext:_context];
	XCTAssertFalse([sheet ensureLoaded:other]);
	XCTAssertEqual([sheet textureResource], resource);
	[self begin];
	TGFrame f;
	[sheet frame:0 into:&f];
	[_batch drawFrame:resource frame:f cx:16 cy:16 halfW:16 halfH:16 r:1 g:1 b:1 a:1];
	[self finish];
	[self pixelX:4 y:4 r:255 g:0 b:0];
}
- (void)testSkidMarksAreCulledPerCamera
{
	TGSkidTrail *trail = [TGSkidTrail new];
	[trail addFromX:-10 y:30 toX:80 y:30 halfWidth:2 alpha:1];
	[trail addFromX:-1 y:0 toX:-1 y:60 halfWidth:3 alpha:1];
	[self begin];
	[trail draw:_batch whiteTexture:[_textures whiteTexture] viewLeft:100 viewTop:0 viewRight:164 viewBottom:64];
	[self finish];
	XCTAssertEqual(_batch.drawCalls, 0);
	[self begin];
	[trail draw:_batch whiteTexture:[_textures whiteTexture] viewLeft:0 viewTop:0 viewRight:64 viewBottom:64];
	[self finish];
	[self pixelX:32 y:30 r:18 g:18 b:20];
	[self pixelX:0 y:10 r:18 g:18 b:20];
	[self pixelX:32 y:10 r:51 g:102 b:153];
	[trail update:10];
	[trail addFromX:0 y:40 toX:64 y:40 halfWidth:2 alpha:1];
	[self begin];
	[trail draw:_batch whiteTexture:[_textures whiteTexture] viewLeft:0 viewTop:0 viewRight:64 viewBottom:64];
	[self finish];
	[self pixelX:32 y:30 r:28 g:43 b:60];
	[self pixelX:32 y:40 r:18 g:18 b:20];
	[trail update:24];
	XCTAssertFalse([trail isEmpty]);
	[trail update:10];
	XCTAssertTrue([trail isEmpty]);
}

- (void)testCameraEffectsPreserveExpectedColor
{
	TGScene *scene = [TGScene new];
	scene.bgRed = 1;
	scene.bgGreen = 0;
	scene.bgBlue = 0;
	scene.bgAlpha = 1;
	scene.cameraEffect = TGPostEffectTint;
	scene.effectTintR = 0;
	scene.effectTintG = 1;
	scene.effectTintB = 1;
	scene.effectIntensity = 1;
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	[renderer surfaceChangedWithWidth:64 height:64];
	_command = [_queue commandBuffer];
	XCTAssertTrue([renderer drawFrame:1 commandBuffer:_command target:_target slot:0]);
	[_command commit];
	[_command waitUntilCompleted];
	XCTAssertEqual(_command.status, MTLCommandBufferStatusCompleted);
	[self readPixels];
	[self pixelX:4 y:4 r:0 g:0 b:0];
	scene.cameraEffect = TGPostEffectGlitch;
	scene.effectIntensity = 0;
	_command = [_queue commandBuffer];
	XCTAssertTrue([renderer drawFrame:2 commandBuffer:_command target:_target slot:1]);
	[_command commit];
	[_command waitUntilCompleted];
	[self readPixels];
	[self pixelX:4 y:4 r:255 g:0 b:0];
}
- (void)testWorldWrapAndParallaxKeepNativeDrawCoordinates
{
	TGSprite *sprite = [TGSprite new];
	sprite.x = 98;
	sprite.y = 20;
	sprite.wrapWorldX = YES;
	sprite.scrollFactor = .5;
	[self begin];
	[_batch begin:_overlay.projection
		screenProjection:_overlay.projection
				 originX:0
				 originY:0
			 screenScale:1
				 travelX:10
				 travelY:8];
	[_batch setWorldWrapX:YES minX:0 maxX:100 referenceX:0];
	XCTAssertEqualWithAccuracy([_batch parallaxX:sprite], 3, .001);
	XCTAssertEqualWithAccuracy([_batch parallaxY:sprite], 24, .001);
	sprite.screenFixed = YES;
	XCTAssertEqualWithAccuracy([_batch parallaxX:sprite], 98, .001);
	XCTAssertEqualWithAccuracy([_batch parallaxY:sprite], 20, .001);
	[self finish];
}

- (void)testStationarySpriteResumesAndUnwinds
{
	MotionReadProbe *s = [MotionReadProbe new];
	[s update:.25f];
	XCTAssertEqual(s.positionReads, 0u);
	TGTween *move = [TGTween new];
	move.toX = @12;
	move.duration = .5f;
	[s addTween:move];
	s.positionReads = 0;
	[s update:.25f];
	XCTAssertGreaterThan(s.positionReads, 0u);
	XCTAssertEqualWithAccuracy(s.frameDeltaX, 6, .001);
	TGTween *fade = [TGTween new];
	fade.toOpacity = @0;
	fade.duration = .25f;
	[s addTween:fade];
	[s clearPositionTweens];
	[s update:.25f];
	XCTAssertEqualWithAccuracy(s.x, 6, .001);
	XCTAssertEqualWithAccuracy(s.opacity, 0, .001);
	XCTAssertEqual(s.frameDeltaX, 0);
	TGTween *cancelled = [TGTween new];
	cancelled.toX = @91;
	cancelled.duration = .25f;
	[s addTween:cancelled];
	[s clearTweens];
	s.positionReads = 0;
	[s update:.25f];
	XCTAssertEqual(s.positionReads, 0u);
	XCTAssertEqualWithAccuracy(s.x, 6, .001);
	s.idleSpeed = 1;
	s.idleAnimation = YES;
	s.idleMovement = 5;
	[s update:.25f];
	XCTAssertGreaterThan(fabsf(s.frameDeltaX) + fabsf(s.frameDeltaY), 0);
	s.idleAnimation = NO;
	[s update:.25f];
	XCTAssertEqualWithAccuracy(s.x, 6, .001);
	XCTAssertEqualWithAccuracy(s.y, 0, .001);
	[s update:.25f];
	XCTAssertEqual(s.frameDeltaY, 0);
	dispatch_sync(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		TGTween *again = [TGTween new];
		again.toX = @14;
		again.duration = .25f;
		[s addTween:again];
	});
	[s update:.25f];
	XCTAssertEqualWithAccuracy(s.x, 14, .001);

	TGAnimation *anim = [[TGAnimation alloc] initWithName:@"wake" frames:@[@1, @2] fps:8 loop:NO];
	[s addAnimation:anim named:@"wake"];
	[s update:.25f];
	XCTAssertTrue([s play:@"wake"]);
	[s update:.15f];
	XCTAssertEqual(s.frame, 2);
	[s stopAnimation];
	[s update:.15f];
	XCTAssertEqual(s.frame, 2);
}

- (void)testManualPauseSurvivesLifecycleWhileOtherViewKeepsRendering
{
	TGScene *a = [TGScene new], *b = [TGScene new];
	CountingRenderer *ra = [[CountingRenderer alloc] initWithScene:a viewProxy:nil],
					 *rb = [[CountingRenderer alloc] initWithScene:b viewProxy:nil];
	atomic_init(&ra->frames, 0);
	atomic_init(&rb->frames, 0);
	atomic_init(&ra->resets, 0);
	atomic_init(&rb->resets, 0);
	__block UIWindow *window;
	__block CountingMetalView *hidden;
	__block TGMetalView *visible;
	void (^setup)(void) = ^{
	  window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 128, 64)];
	  window.rootViewController = [UIViewController new];
	  [window makeKeyAndVisible];
	  hidden = [[CountingMetalView alloc] initWithFrame:CGRectMake(0, 0, 64, 64) renderer:ra];
	  atomic_init(&hidden->ticks, 0);
	  visible = [[TGMetalView alloc] initWithFrame:CGRectMake(64, 0, 64, 64) renderer:rb];
	  [window.rootViewController.view addSubview:hidden];
	  [window.rootViewController.view addSubview:visible];
	  [hidden pauseRendering];
	  [hidden startRendering];
	  [visible startRendering];
	  [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification
														object:nil];
	};
	if (NSThread.isMainThread)
		setup();
	else
		dispatch_sync(dispatch_get_main_queue(), setup);
	XCTestExpectation *first = [self expectationWithDescription:@"visible view renders independently"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
	  [first fulfill];
	});
	[self waitForExpectations:@[ first ] timeout:4];
	XCTAssertEqual(atomic_load(&hidden->ticks), 0u);
	XCTAssertEqual(atomic_load(&ra->frames), 0u);
	XCTAssertGreaterThan(atomic_load(&rb->frames), 0u);
	unsigned resets = atomic_load(&rb->resets);
	[NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification
													  object:nil];
	[hidden resumeRendering];
	XCTestExpectation *background =
		[self expectationWithDescription:@"explicit resume cannot bypass app suspension"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
	  [background fulfill];
	});
	[self waitForExpectations:@[ background ] timeout:4];
	XCTAssertEqual(atomic_load(&hidden->ticks), 0u);
	XCTAssertEqual(atomic_load(&ra->frames), 0u);
	[NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification
													  object:nil];
	XCTestExpectation *resumed = [self expectationWithDescription:@"resumes after foreground"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
	  [resumed fulfill];
	});
	[self waitForExpectations:@[ resumed ] timeout:4];
	XCTAssertGreaterThan(atomic_load(&hidden->ticks), 0u);
	XCTAssertGreaterThan(atomic_load(&ra->frames), 0u);
	XCTAssertGreaterThan(atomic_load(&rb->resets), resets);
	[hidden pauseRendering];
	XCTestExpectation *paused = [self expectationWithDescription:@"stop a sleeping render thread"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
	  [paused fulfill];
	});
	[self waitForExpectations:@[ paused ] timeout:4];
	[hidden stopRendering];
	[visible stopRendering];
	unsigned stopped = atomic_load(&ra->frames);
	XCTestExpectation *closed = [self expectationWithDescription:@"closed view submits no more frames"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
	  [closed fulfill];
	});
	[self waitForExpectations:@[ closed ] timeout:4];
	XCTAssertEqual(atomic_load(&ra->frames), stopped);
	void (^cleanup)(void) = ^{
	  [hidden removeFromSuperview];
	  [visible removeFromSuperview];
	  window.hidden = YES;
	};
	if (NSThread.isMainThread)
		cleanup();
	else
		dispatch_sync(dispatch_get_main_queue(), cleanup);
}

- (void)testWrappingAndAttachmentPasses
{
	for (NSNumber *childFirst in @[@NO, @YES]) {
		TGScene *scene = [TGScene new];
		TGSprite *body = [TGSprite new], *child = [TGSprite new], *tag = [TGSprite new];
		body.x = 30;
		body.opacity = child.opacity = .5f;
		body.zIndex = childFirst.boolValue ? 1 : -1;
		tag.zIndex = -body.zIndex;
		body.linearDamping = child.linearDamping = 1;
		body.velocityX = child.velocityY = 2;
		child.attachTarget = body;
		child.attachOffsetX = 4;
		tag.attachTarget = child;
		tag.attachOffsetY = 7;
		body.collisionGroup = tag.collisionGroup = @"body";
		[scene add:body];
		[scene add:child];
		[scene add:tag];
		[scene update:1.f / 60];
		XCTAssertEqual(body.taggedIndex, childFirst.boolValue ? 1 : 0);
		XCTAssertEqual(tag.taggedIndex, childFirst.boolValue ? 0 : 1);
		XCTAssertEqual(body.velocityX, 0);
		XCTAssertEqual(child.velocityY, 0);
		XCTAssertEqual(tag.x, body.x + 4);
		XCTAssertEqual(tag.y, body.y + 7);
		XCTAssertEqual([tag effectiveOpacity], .25f);

		tag.dragged = YES;
		tag.x = 90;
		body.opacity = .25f;
		body.visible = NO;
		[scene update:1.f / 60];
		XCTAssertEqual(tag.taggedIndex, 0);
		XCTAssertEqual(tag.x, 90);
		XCTAssertEqual([tag effectiveOpacity], .125f);

		scene.worldWidth = scene.worldHeight = 100;
		body.visible = YES;
		body.wrapAround = YES;
		body.width = body.height = 10;
		body.x = 107;
		body.y = -7;
		tag.dragged = NO;
		[scene update:1.f / 60];
		XCTAssertEqual(body.x, -5);
		XCTAssertEqual(body.y, 105);
		XCTAssertEqual(tag.x, body.x + 4);
		XCTAssertEqual(tag.y, body.y + 7);
	}
}

- (void)testMotionCopyCanMoveBetweenScenes
{
	TGScene *first = [TGScene new], *second = [TGScene new];
	TGSprite *source = [TGSprite new], *copy = [TGSprite new];
	[first add:source];
	[first add:copy];
	XCTAssertTrue([first beginMotionTrack:source capacity:10]);
	[first update:.0625f];
	NSString *take = [first splitMotionTrack:62.5 keep:YES];
	XCTAssertTrue([first playMotionTrack:copy offset:0 encoded:take duration:63]);
	[first remove:copy];
	[second add:copy];
	copy.visible = YES;
	[first update:.0625f];
	XCTAssertTrue(copy.visible);
	[first endMotionTrack];
	[second remove:copy];
	[first add:copy];
	XCTAssertTrue([first startMotionCapture:source capacity:10]);
	[first update:.0625f];
	XCTAssertTrue([first playMotionCapture:copy zOffset:0]);
	[first remove:copy];
	[second add:copy];
	copy.visible = YES;
	[first clear];
	XCTAssertTrue(copy.visible);
}

- (void)testMotionPauseAndRemoval
{
	TGScene *scene = [TGScene new];
	TGSprite *source = [TGSprite new], *copy = [TGSprite new];
	[scene add:source];
	[scene add:copy];
	source.velocityX = 100;
	XCTAssertTrue([scene beginMotionTrack:source capacity:20]);
	[scene update:.0625f];
	scene.timeScale = 0;
	[scene update:.0625f];
	XCTAssertEqual([scene motionTrackTime], 62.5);
	scene.timeScale = 1;
	[scene update:.0625f];
	NSString *take = [scene splitMotionTrack:125 keep:YES];
	XCTAssertTrue([scene playMotionTrack:copy offset:-1 encoded:take duration:125]);
	[scene update:.0625f];
	XCTAssertEqualWithAccuracy(copy.x, 6.25, .001);
	[scene remove:source];
	[scene update:.0625f];
	XCTAssertFalse(copy.visible);
	XCTAssertEqual([scene motionTrackTime], -1);
	[scene add:source];
	XCTAssertTrue([scene startMotionCapture:source capacity:20]);
	[scene update:.0625f];
	XCTAssertTrue([scene playMotionCapture:copy zOffset:0]);
	[scene update:.0625f];
	XCTAssertTrue(copy.visible);
	[scene clear];
	XCTAssertFalse(copy.visible);
	XCTAssertNil([scene endMotionCapture:YES]);
}

- (void)testHudIsCompositedAfterTheCameraTint
{
	TGScene *scene = [TGScene new];
	scene.cameraEffect = TGPostEffectTint;
	scene.effectTintR = 0;
	scene.effectTintG = 0;
	scene.effectTintB = 0;
	scene.effectIntensity = 1;
	scene.hud.enabled = YES;
	scene.stats.enabled = YES;
	TGFrameStatsSnapshot snapshot = {0};
	[scene.hud update:snapshot];
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	[renderer surfaceChangedWithWidth:64 height:64];
	_command = [_queue commandBuffer];
	XCTAssertTrue([renderer drawFrame:1 commandBuffer:_command target:_target slot:0]);
	[_command commit];
	[_command waitUntilCompleted];
	[self readPixels];
	const uint8_t *pixels = _pixels.bytes;
	BOOL hasHudColor = NO;
	for (int i = 0; i < 64 * 64; i++)
		if (pixels[i * 4 + 2] > 100 && pixels[i * 4 + 1] > 100)
			hasHudColor = YES;
	XCTAssertTrue(hasHudColor, @"camera tint must not black out the native HUD text");
	XCTAssertTrue([scene.hud hitTestX:10 y:10]);
}
- (void)testTileParticleRopeAndBitmapTextUseMetalTextureReferences
{
	ImageLoader *loader = [self loader];
	TGSpriteSheet *sheet = [self sheet:loader];
	TGTileLayer *layer = [TGTileLayer new];
	layer.sheet = sheet;
	layer.tileWidth = 16;
	layer.tileHeight = 16;
	int32_t tiles[2] = {0, -1};
	[layer setGridCols:2 rows:1 tiles:tiles count:2];
	TGParticleEmitter *emitter = [TGParticleEmitter new];
	emitter.sheet = sheet;
	emitter.x = 16;
	emitter.y = 48;
	emitter.speed = 0;
	emitter.size = 16;
	emitter.rate = 0;
	[emitter emit:1];
	[emitter update:0];
	TGRope *rope = [TGRope new];
	rope.sheet = sheet;
	rope.x = 48;
	rope.y = 32;
	rope.segments = 1;
	rope.segmentLength = 16;
	rope.thickness = 8;
	[rope update:0];
	TGBitmapFont *font = [TGBitmapFont gridFontWithSheet:sheet characters:@"A" charWidth:2 charHeight:2];
	TGTextSprite *text = [TGTextSprite new];
	text.font = font;
	text.text = @"A";
	text.x = 40;
	text.y = 0;
	text.anchorX = 0;
	text.anchorY = 0;
	text.scaleX = 8;
	text.scaleY = 8;
	[self begin];
	[layer draw:_batch viewLeft:0 viewTop:0 viewRight:64 viewBottom:64];
	[emitter draw:_batch];
	[rope draw:_batch];
	[_batch draw:text];
	[self finish];
	[self pixelX:4 y:4 r:255 g:0 b:0];
	[self pixelX:24 y:4 r:51 g:102 b:153];
	[self pixelX:12 y:44 r:255 g:0 b:0];
	[self pixelX:44 y:4 r:255 g:0 b:0];
	const uint8_t *pixels = _pixels.bytes;
	int i = (40 * 64 + 48) * 4;
	XCTAssertTrue(pixels[i + 2] != 51 || pixels[i + 1] != 102 || pixels[i] != 153,
				  @"rope segment must be drawn");
}
- (void)testGlowAndFlashUseTheSilhouettePipeline
{
	ImageLoader *loader = [self loader];
	TGSprite *sprite = [TGSprite new];
	sprite.sheet = [self sheet:loader];
	sprite.x = 32;
	sprite.y = 32;
	sprite.scaleX = 8;
	sprite.scaleY = 8;
	sprite.glowBlur = 4;
	sprite.glowOpacity = 1;
	sprite.glowR = 1;
	sprite.glowG = 0;
	sprite.glowB = 1;
	sprite.flashRemaining = 1;
	sprite.flashDuration = 1;
	sprite.flashR = 0;
	sprite.flashG = 1;
	sprite.flashB = 0;
	// The first draw queues the silhouette. As in the renderer, only
	// the next frame can sample the offscreen blur.
	[self begin];
	[_batch draw:sprite];
	[self finish];
	[self pixelX:28 y:28 r:0 g:255 b:0];
	[self pixelX:22 y:32 r:51 g:102 b:153];
	[self begin];
	[_batch draw:sprite];
	[self finish];
	[self pixelX:28 y:28 r:0 g:255 b:0];
	const uint8_t *p = _pixels.bytes;
	int i = (32 * 64 + 22) * 4;
	XCTAssertGreaterThan(p[i + 2], 51);
	XCTAssertGreaterThan(p[i], 153);
}

- (void)testAlternatingTexturesRetainPixelsWithinAReasonableMemoryBudget
{
	TGTextureManager *other = [[TGTextureManager alloc] initWithContext:_context];
	TGMetalTexture *a = [_textures whiteTexture], *b = [other whiteTexture];
	BudgetContext *budget = [BudgetContext new];
	RecordingDevice *recorder = [RecordingDevice new];
	recorder.realDevice = _context.device;
	budget.recorder = recorder;
	_batch = [[TGSpriteBatch alloc] initWithContext:budget];
	[self begin];
	TGFrame f = {0, 0, 1, 1, 1, 1};
	[_batch drawFrame:a frame:f cx:8 cy:8 halfW:8 halfH:8 r:1 g:0 b:0 a:1];
	for (int i = 0; i < 1000; i++)
		[_batch drawFrame:i % 2 ? a : b frame:f cx:48 cy:48 halfW:8 halfH:8 r:0 g:1 b:0 a:1];
	[self finish];
	NSUInteger allocated = recorder.requestedBytes;
	XCTAssertLessThan(allocated, 16u * 1024u * 1024u,
					  @"1000 tiny flushes must not retain 192 MB of full-size buffers");
	[self pixelX:4 y:4 r:255 g:0 b:0];
	[self pixelX:48 y:48 r:0 g:255 b:0];
}

- (void)testCappedPresentationUsesAtMostTwoRefreshes
{
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:[TGScene new] viewProxy:nil];
	TGMetalView *view = [[TGMetalView alloc] initWithFrame:CGRectMake(0, 0, 64, 64) renderer:renderer];
	DisplayTick *tick = [self tickAt:1];
	CADisplayLink *link = (CADisplayLink *)tick;
	int *cap = NativeIvar(view, "_appliedMaxFps");
	tick.targetTimestamp = 1 + 1.0 / 30;
	XCTAssertEqual([view presentationTimeForLink:link], 0); // automatic
	*cap = 30;
	XCTAssertEqualWithAccuracy([view presentationTimeForLink:link], tick.targetTimestamp, 1e-9);
	*cap = 15;
	tick.targetTimestamp = 1 + 1.0 / 15;
	XCTAssertEqualWithAccuracy([view presentationTimeForLink:link], 1 + 2.0 / 60, 1e-9);
	*cap = 60;
	tick.targetTimestamp = 1 + 1.0 / 60;
	XCTAssertEqual([view presentationTimeForLink:link], 0); // full rate
	tick.duration = 1.0 / 120;
	XCTAssertEqualWithAccuracy([view presentationTimeForLink:link], tick.targetTimestamp, 1e-9);
	tick.duration = 0;
	XCTAssertEqual([view presentationTimeForLink:link], 0);
}

- (void)testDrawableFollowsDisplayScaleOnLayout
{
	TGScene *scene = [TGScene new];
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	TGMetalView *view = [[TGMetalView alloc] initWithFrame:CGRectMake(0, 0, 80, 40) renderer:renderer];
	CAMetalLayer *layer = (CAMetalLayer *)view.layer;
	CGFloat scale = UIScreen.mainScreen.scale;
	XCTAssertEqualWithAccuracy(view.contentScaleFactor, scale, .001);
	XCTAssertEqualWithAccuracy(layer.contentsScale, scale, .001);
	XCTAssertEqualWithAccuracy(renderer.screenScale, scale, .001);
	XCTAssertEqual(layer.drawableSize.width, 80 * scale);
	XCTAssertEqual(layer.drawableSize.height, 40 * scale);
	view.bounds = CGRectMake(0, 0, 111.5, 61.5);
	[view setNeedsLayout];
	[view layoutIfNeeded];
	XCTAssertEqual(layer.drawableSize.width, floor(111.5 * scale));
	XCTAssertEqual(layer.drawableSize.height, floor(61.5 * scale));
}

- (void)testScreenFixedDragKeepsGrabPointDuringCameraUpdates
{
	TGScene *scene = [MovingTouchScene new];
	TGTouchController *input = [[TGTouchController alloc] initWithScene:scene viewProxy:nil contentScale:2];
	TGSprite *sprite = [TGSprite new];
	sprite.width = sprite.height = 80;
	sprite.x = 100;
	sprite.y = 150;
	sprite.screenFixed = sprite.draggable = YES;
	[scene add:sprite];
	FixedTouch *touch = [FixedTouch new];
	NSSet *touches = [NSSet setWithObject:touch];
	touch.point = CGPointMake(57, 63); // Offset (+14, -24) in surface pixels.
	[input touchesBegan:touches inView:nil];
	scene.cameraScale = 2;
	touch.point = CGPointMake(58, 63);
	[input touchesMoved:touches inView:nil];
	XCTAssertFalse(sprite.dragged);
	touch.point = CGPointMake(97, 73);
	[input touchesMoved:touches inView:nil];
	XCTAssertTrue(sprite.dragged);
	XCTAssertEqual(sprite.x, 180);
	XCTAssertEqual(sprite.y, 170);
	scene.cameraY += 120;
	scene.cameraScale = 0.5;
	touch.point = CGPointMake(44, 81);
	[input touchesMoved:touches inView:nil];
	XCTAssertEqual(sprite.x, 74);
	XCTAssertEqual(sprite.y, 186);
	[input touchesEnded:touches inView:nil];
	XCTAssertFalse(sprite.dragged);
}

- (void)testChangingDisplayScaleUpdatesTouchCoordinatesAndSlop
{
	TGScene *scene = [TGScene new];
	TGTouchController *touch = [[TGTouchController alloc] initWithScene:scene viewProxy:nil contentScale:1];
	if ([touch respondsToSelector:@selector(updateContentScale:)])
		[touch updateContentScale:2];
	CGPoint point = [touch surfacePoint:(UITouch *)[FixedTouch new] inView:nil];
	XCTAssertEqualWithAccuracy(point.x, 20, .001);
	XCTAssertEqualWithAccuracy(point.y, 30, .001);
	XCTAssertEqualWithAccuracy([touch worldSlop], 16, .001);
	scene.cameraScale = 2;
	XCTAssertEqualWithAccuracy([touch worldSlop], 8, .001);
}

- (EmptyDrawableView *)scheduledView:(TGSceneRenderer *)renderer
{
	EmptyDrawableView *view = [[EmptyDrawableView alloc] initWithFrame:CGRectMake(0, 0, 64, 64)
															  renderer:renderer];
	atomic_store((atomic_bool *)NativeIvar(view, "_running"), true);
	atomic_store((atomic_bool *)NativeIvar(view, "_appActive"), true);
	return view;
}
- (DisplayTick *)tickAt:(double)time
{
	DisplayTick *tick = [DisplayTick new];
	tick.timestamp = time;
	tick.targetTimestamp = time + 1.0 / 60;
	tick.duration = 1.0 / 60;
	return tick;
}
- (void)testDisplayCadenceAndClockReset
{
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:[TGScene new] viewProxy:nil];
	for (NSNumber *rate in @[@30, @60.045, @90, @120]) {
		[renderer resetClock];
		double step = 1 / rate.doubleValue;
		XCTAssertEqual([renderer stepTimeAt:1], 0);
		for (int i = 1; i <= 3600; i++) {
			double tick = 1 + i * step;
			XCTAssertEqualWithAccuracy([renderer stepTimeAt:tick], step, 1e-7);
			if (i == 90) {
				XCTAssertEqual([renderer stepTimeAt:tick], 0);
				XCTAssertEqual([renderer stepTimeAt:tick - step], 0);
			}
		}
		XCTAssertEqualWithAccuracy([renderer stepTimeAt:200], .1, 1e-7);
	}
}

- (void)testBackpressurePreservesClockAndClampedRecovery
{
 for (NSNumber *busy in @[@NO, @YES]) {
  TGScene *scene = [TGScene new];
  TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
  [renderer surfaceCreated];
  EmptyDrawableView *view = [self scheduledView:renderer];
  id<MTLCommandBuffer> first = [_queue commandBuffer];
  XCTAssertTrue([renderer drawFrame:1 commandBuffer:first target:_target slot:0]);
  [first commit]; [first waitUntilCompleted];
  dispatch_semaphore_t __unsafe_unretained *slots =
   (dispatch_semaphore_t __unsafe_unretained *)NativeIvar(view, "_slots");
  if (busy.boolValue) dispatch_semaphore_wait(slots[0], DISPATCH_TIME_NOW);
  [view tick:(CADisplayLink *)[self tickAt:1.05]];
  if (busy.boolValue) dispatch_semaphore_signal(slots[0]);
  XCTAssertFalse(*(BOOL *)NativeIvar(view, "_clockStale"), @"GPU/drawable pressure is not suspension");
  XCTAssertEqual(*(CFTimeInterval *)NativeIvar(renderer, "_lastFrameTime"), 1);
  // Resume through the production renderer; elapsed time is retained and capped.
  id<MTLCommandBuffer> recovered = [_queue commandBuffer];
  XCTAssertTrue([renderer drawFrame:1.25 commandBuffer:recovered target:_target slot:1]);
  [recovered commit]; [recovered waitUntilCompleted];
  XCTAssertEqualWithAccuracy(*(float *)NativeIvar(renderer, "_effectTime"), .1, .0001);
  [view pauseRendering];
  [view tick:(CADisplayLink *)[self tickAt:2]];
  XCTAssertTrue(*(BOOL *)NativeIvar(view, "_clockStale"), @"explicit pause must still reset on resume");
  [view stopRendering];
 }
}

- (void)testDecodeDoesNotBlockQueriesDisposeOrInvalidation
{
 for (NSNumber *dispose in @[@NO, @YES]) {
  BlockingImageLoader *loader = [BlockingImageLoader new];
  loader.image = [self loader].image;
  loader.entered = dispatch_semaphore_create(0);
  loader.proceed = dispatch_semaphore_create(0);
  TGSpriteSheet *sheet = [[TGSpriteSheet alloc] initWithLoader:loader gridFrameWidth:2 gridFrameHeight:2];
  dispatch_semaphore_t finished = dispatch_semaphore_create(0), accessed = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
   [sheet ensureLoaded:self->_textures];
   dispatch_semaphore_signal(finished);
  });
  XCTAssertEqual(dispatch_semaphore_wait(loader.entered, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
   (void)[sheet textureResource]; (void)[sheet frameCount];
   // Another view must not run a duplicate decoder or wait for this load.
   [sheet ensureLoaded:self->_textures];
   if (dispose.boolValue) [sheet dispose]; else [sheet invalidateTexture];
   dispatch_semaphore_signal(accessed);
  });
  long accessResult = dispatch_semaphore_wait(accessed, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
  dispatch_semaphore_signal(loader.proceed); // Always release the worker, including failed assertions.
  XCTAssertEqual(accessResult, 0, @"metadata/lifecycle access must not wait for decode");
  XCTAssertEqual(dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)), 0);
  if (accessResult != 0) dispatch_semaphore_wait(accessed, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
  XCTAssertNil([sheet textureResource], @"an invalidated or disposed load must not publish");
  XCTAssertEqual(loader.loads, 1);
  XCTAssertEqual([sheet ensureLoaded:_textures], !dispose.boolValue);
  XCTAssertEqual(loader.loads, dispose.boolValue ? 1 : 2);
 }
}

- (void)testGpuSlotPressureRemainsVisibleInDroppedFrameCount
{
	TGScene *scene = [TGScene new];
	scene.stats.enabled = YES;
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	EmptyDrawableView *view = [self scheduledView:renderer];
	*(CFTimeInterval *)NativeIvar(view, "_previousDisplayTimestamp") = 1;
	dispatch_semaphore_t __unsafe_unretained *slots =
		(dispatch_semaphore_t __unsafe_unretained *)NativeIvar(view, "_slots");
	dispatch_semaphore_wait(slots[0], DISPATCH_TIME_NOW);
	[view tick:(CADisplayLink *)[self tickAt:1.10]];
	dispatch_semaphore_signal(slots[0]);
	[view tick:(CADisplayLink *)[self tickAt:1.15]];
	TGFrameStatsSnapshot stats = [scene.stats closeWindow:CACurrentMediaTime()];
	XCTAssertEqual(stats.droppedFrames, 8);
	[view stopRendering];
}
- (void)testMultipleCommandFailuresAndMissingDrawableAreCountedSeparately
{
	TGScene *scene = [TGScene new];
	scene.stats.enabled = YES;
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	EmptyDrawableView *view = [self scheduledView:renderer];
	id completion = object_getIvar(view, class_getInstanceVariable([TGMetalView class], "_completion"));
	atomic_store((atomic_uint *)NativeIvar(completion, "failures"), 2);
	[view tick:(CADisplayLink *)[self tickAt:1]];
	TGFrameStatsSnapshot stats = [scene.stats closeWindow:CACurrentMediaTime()];
	XCTAssertEqual(stats.presentFailures, 3);
	[view stopRendering];
}

- (void)testDrawableAcquisitionTimeIsReportedAsPresentationCost
{
	TGScene *scene = [TGScene new];
	scene.stats.enabled = YES;
	TGSceneRenderer *renderer = [[TGSceneRenderer alloc] initWithScene:scene viewProxy:nil];
	[renderer surfaceCreated];
	EmptyDrawableView *view = [self scheduledView:renderer];
	((EmptyDrawableLayer *)view.layer).acquisitionDelay = .04;
	[view tick:(CADisplayLink *)[self tickAt:1]];
	TGFrameStatsSnapshot stats = [scene.stats closeWindow:CACurrentMediaTime()];
	XCTAssertGreaterThanOrEqual(stats.averagePresentMs, 30);
	[view stopRendering];
}
@end
