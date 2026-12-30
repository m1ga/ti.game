#import "TGSceneRenderer.h"
#import "TGBitmapFont.h"
#import "TGDebugHud.h"
#import "TGFrameStats.h"
#import "TGParticleEmitter.h"
#import "TGPostEffect.h"
#import "TGRope.h"
#import "TGScene.h"
#import "TGScreenOverlay.h"
#import "TGSkidTrail.h"
#import "TGSprite.h"
#import "TGSpriteBatch.h"
#import "TGSpriteSheet.h"
#import "TGTextureManager.h"
#import "TGTileLayer.h"

#import <QuartzCore/QuartzCore.h>
#import <TitaniumKit/TitaniumKit.h>
#import <math.h>

/** Column-major orthographic projection, like android.opengl.Matrix.orthoM. */
static void orthoM(float *m, float left, float right, float bottom, float top,
				   float near, float far)
{
	memset(m, 0, sizeof(float) * 16);
	m[0] = 2.0f / (right - left);
	m[5] = 2.0f / (top - bottom);
	m[10] = -2.0f / (far - near);
	m[12] = -(right + left) / (right - left);
	m[13] = -(top + bottom) / (top - bottom);
	m[14] = -(far + near) / (far - near);
	m[15] = 1.0f;
}

// Indices refer only to this frame's sorted snapshot. The scratch buffer
// never retains sprites or textures, and never goes to the GPU.
typedef struct {
	float x, y, width, height, opacity;
} TGProjection;

typedef struct {
	NSUInteger index;
	TGProjection quad;
} TGMaskItem;

@implementation TGSceneRenderer {
	NSMutableData *_maskItems;
	TGScene *_scene;
	__weak TiProxy *_viewProxy; // fires 'resize', 'performance'
	TGSpriteBatch *_batch;
	TGTextureManager *_textures;
	TGPostEffect *_postEffect;
	id<MTLTexture> _lightMask;
	TGScreenOverlay *_overlay;
	TGFrameStats *_stats; // scene.stats — the proxy toggles it
	float _projection[16];
	float _screenProjection[16]; // screenFixed sprites
	CFTimeInterval _lastFrameTime;
	float _effectTime; // drives the glitch animation
	float _debugAabb[4];
	float _debugBox[5];
	float _debugCorners[8];
	BOOL _wasMeasuring;
	NSMutableSet<TGSpriteSheet *> *_preparedSheets;
}

- (instancetype)initWithScene:(TGScene *)scene viewProxy:(TiProxy *)viewProxy
{
	if (self = [super init]) {
		_scene = scene;
		_viewProxy = viewProxy;
		TGMetalContext *context = [TGMetalContext sharedContext];
		if (!context) return nil;
		_batch = [[TGSpriteBatch alloc] initWithContext:context];
		if (!_batch) return nil;
		_textures = [[TGTextureManager alloc] initWithContext:context];
		_postEffect = [[TGPostEffect alloc] initWithContext:context];
		_overlay = [[TGScreenOverlay alloc] init];
		_stats = scene.stats;
		_preparedSheets = [NSMutableSet set];
		_screenScale = 1.0f;
	}
	return self;
}

- (BOOL)isMeasuring
{
	return _stats.enabled;
}

- (void)surfaceCreated
{
	[self resetClock];
}

- (void)surfaceChangedWithWidth:(int)width height:(int)height
{
	_surfaceWidth = width;
	_surfaceHeight = height;
	_scene.worldWidth = width;
	_scene.worldHeight = height;

	orthoM(_projection, 0.0f, width, height, 0.0f, -1.0f, 1.0f);
	[_overlay surfaceChangedWithWidth:width height:height];

	// The real scene coordinate space — build/relayout levels on this,
	// not on the display size
	TiProxy *proxy = _viewProxy;
	if (proxy != nil && [proxy _hasListeners:@"resize"]) {
		[proxy fireEvent:@"resize" withObject:@{
			@"width": @(width),
			@"height": @(height)
		}];
	}
}

static BOOL TGIsLightSource(TGBlendMode mode)
{
	return mode == TGBlendModeLight || mode == TGBlendModeLightAccent;
}

- (void)resetClock
{
	_lastFrameTime = 0;
	[_stats reset];
}

- (float)stepTimeAt:(CFTimeInterval)time
{
	// A duplicate or stale callback cannot move the simulation clock back.
	if (time <= _lastFrameTime) return 0;
	CFTimeInterval dt = _lastFrameTime ? time - _lastFrameTime : 0;
	_lastFrameTime = time;
	return (float)MIN(dt, 0.1);
}

- (BOOL)drawFrame:(CFTimeInterval)frameTime commandBuffer:(id<MTLCommandBuffer>)command
           target:(id<MTLTexture>)target slot:(NSUInteger)slot
{
	int effectMode = _scene.cameraEffect;
	BOOL effectActive = effectMode != TGPostEffectNone && [_postEffect beginWithWidth:_surfaceWidth height:_surfaceHeight];
	// Glow masks requested last frame are blurred in their own offscreen
	// passes now, ahead of the scene's pass in this command buffer
	[_batch beginFrameWithEncoder:nil slot:slot];
	[_batch buildGlowMasksWithCommandBuffer:command];
	_batch.lightMask = nil;
	float dt = [self stepTimeAt:frameTime];

	// One atomic read decides whether this frame is measured at all.
	// Everything below that reads a clock sits behind it.
	const BOOL measuring = _stats.enabled;
	if (!measuring && _wasMeasuring) {
		[_stats reset];
	}
	_wasMeasuring = measuring;

	CFTimeInterval phaseStart = measuring ? CACurrentMediaTime() : 0;
	NSArray<TGParticleEmitter *> *emitters;
	NSArray<TGRope *> *ropes;
	NSArray<TGTileLayer *> *layers;
	NSArray<TGSprite *> *sprites = [_scene prepareFrame:dt emitters:&emitters ropes:&ropes layers:&layers];
	if (measuring) {
		_stats.updateMs = (CACurrentMediaTime() - phaseStart) * 1000.0;
	}
	// Wrapped: the glitch shader multiplies uTime by 40, and an unbounded
	// accumulator loses its sub-frame resolution within minutes (goes NaN
	// after ~27 min in fp16). 60 s is a whole number of every period the
	// shader uses, so the wrap itself is invisible.
	_effectTime = fmodf(_effectTime + dt, 60.0f);

	// Projection follows the camera (position, zoom, shake) — sprites
	// live in world coordinates
	float scale = MAX(0.0001f, _scene.cameraScale);
	float left = [_scene viewOriginX] + _scene.shakeOffsetX;
	float top = [_scene viewOriginY] + _scene.shakeOffsetY;
	float visibleW = _surfaceWidth / scale;
	float visibleH = _surfaceHeight / scale;
	float right = left + visibleW;
	float bottom = top + visibleH;
	orthoM(_projection, left, right, bottom, top, -1.0f, 1.0f);
	orthoM(_screenProjection, 0.0f, _surfaceWidth, _surfaceHeight, 0.0f, -1.0f, 1.0f);



	// Sheets unloaded from JS free their texture here, on the render thread
	[_textures deleteDisposed];

	// Lazy texture upload happens here, on the render thread. A shared sheet
	// is prepared once per frame even when many sprites reference it.
	if (measuring) {
		phaseStart = CACurrentMediaTime();
	}
	[_preparedSheets removeAllObjects];
	// Mask preparation runs before begin. The last pass may have drawn a HUD.
	float travelX = _scene.cameraX + _scene.shakeOffsetX;
	float travelY = _scene.cameraY + _scene.shakeOffsetY;
	[_batch setCameraTravelX:travelX y:travelY];
	[_batch setWorldWrapX:_scene.worldWrapXEnabled minX:_scene.worldWrapMinX
					 maxX:_scene.worldWrapMaxX referenceX:left + visibleW * 0.5f];
	BOOL hasLight = NO;
	NSUInteger maskCount = 0, index = 0;
	NSUInteger capacity = _maskItems.length / sizeof(TGMaskItem);
	TGMaskItem *items = _maskItems.mutableBytes;
	for (TGSprite *s in sprites) {
		[self ensureSheetLoadedOnce:s.sheet];
		TGBlendMode mode = s.blendMode;
		BOOL light = TGIsLightSource(mode);
		if (light || mode == TGBlendModeLitCover) {
			if (maskCount == capacity) {
				capacity = MAX(32, capacity * 2);
				if (!_maskItems) _maskItems = [NSMutableData data];
				_maskItems.length = capacity * sizeof(TGMaskItem);
				items = _maskItems.mutableBytes;
			}
			TGMaskItem *item = &items[maskCount++];
			item->index = index;
			item->quad = [self project:s left:left top:top right:right bottom:bottom];
			if (light && item->quad.opacity > 0) hasLight = YES;
		}
		index++;
	}
	for (TGParticleEmitter *e in emitters) {
		[self ensureSheetLoadedOnce:e.sheet];
	}
	for (TGRope *rope in ropes) {
		[self ensureSheetLoadedOnce:rope.sheet];
	}
	for (TGTileLayer *layer in layers) {
		[self ensureSheetLoadedOnce:layer.sheet];
	}
	if (measuring) {
		_stats.texturePrepareMs = (CACurrentMediaTime() - phaseStart) * 1000.0;
		phaseStart = CACurrentMediaTime();
	}

	int maskCalls = 0, maskSwitches = 0;
	if (hasLight) {
		NSUInteger mw = (_surfaceWidth + 3) / 4, mh = (_surfaceHeight + 3) / 4;
		if (!_lightMask || _lightMask.width != mw || _lightMask.height != mh) {
			MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
				width:mw height:mh mipmapped:NO];
			desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
			desc.storageMode = MTLStorageModePrivate;
			_lightMask = [target.device newTextureWithDescriptor:desc];
		}
		if (_lightMask) {
			MTLRenderPassDescriptor *mask = [MTLRenderPassDescriptor renderPassDescriptor];
			mask.colorAttachments[0].texture = _lightMask;
			mask.colorAttachments[0].loadAction = MTLLoadActionClear;
			mask.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
			mask.colorAttachments[0].storeAction = MTLStoreActionStore;
			id<MTLRenderCommandEncoder> lights = [command renderCommandEncoderWithDescriptor:mask];
			if (!lights) return NO;
			[_batch setRenderEncoder:lights];
			[_batch begin:_projection screenProjection:_screenProjection originX:left originY:top
			  screenScale:scale travelX:travelX travelY:travelY];
			_batch.maskPass = YES;
			for (NSUInteger i = 0; i < maskCount; i++) {
				TGProjection q = items[i].quad;
				if (q.opacity > 0) {
					[_batch draw:sprites[items[i].index] x:q.x y:q.y width:q.width height:q.height opacity:q.opacity];
				}
			}
			[_batch end];
			_batch.maskPass = NO;
			[lights endEncoding];
			maskCalls = _batch.drawCalls;
			maskSwitches = _batch.textureSwitches;
			_batch.lightMask = _lightMask;
		}
	}
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = effectActive ? _postEffect.target : target;
	pass.colorAttachments[0].loadAction = MTLLoadActionClear;
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	pass.colorAttachments[0].clearColor = MTLClearColorMake(_scene.bgRed, _scene.bgGreen, _scene.bgBlue, _scene.bgAlpha);
	id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
	if (!encoder) return NO;
	[_batch setRenderEncoder:encoder];
	[_batch begin:_projection screenProjection:_screenProjection originX:left originY:top
			  screenScale:scale travelX:travelX travelY:travelY];
	// Skid marks slot between background (zIndex <= 0, e.g. the track)
	// and foreground sprites (the car), so they overlay the road but
	// stay under whatever drives across them. Emitters merge into the
	// sprite pass by zIndex; on equal zIndex, particles draw on top.
	// Tile layers merge the same way but draw UNDER sprites of equal
	// zIndex — a floor is the backdrop of whatever stands on it.
	BOOL trailDrawn = NO;
	NSUInteger nextEmitter = 0;
	NSUInteger nextRope = 0;
	NSUInteger nextLayer = 0;
	int visibleSprites = 0;
	NSUInteger nextMask = 0;
	index = 0;
	for (TGSprite *s in sprites) {
		while (nextLayer < layers.count && layers[nextLayer].zIndex <= s.zIndex) {
			[layers[nextLayer++] draw:_batch viewLeft:left viewTop:top viewRight:right viewBottom:bottom];
		}
		if (!trailDrawn && s.zIndex > 0) {
			[self drawSkidTrailLeft:left top:top right:right bottom:bottom];
			trailDrawn = YES;
		}
		while (nextEmitter < emitters.count && emitters[nextEmitter].zIndex < s.zIndex) {
			[emitters[nextEmitter++] draw:_batch];
		}
		while (nextRope < ropes.count && ropes[nextRope].zIndex < s.zIndex) {
			[ropes[nextRope++] draw:_batch];
		}
		TGProjection q = nextMask < maskCount && items[nextMask].index == index
			? items[nextMask++].quad : [self project:s left:left top:top right:right bottom:bottom];
		if (q.opacity > 0) {
			visibleSprites++;
			[_batch draw:s x:q.x y:q.y width:q.width height:q.height opacity:q.opacity];
		}
		index++;
	}
	if (!trailDrawn) {
		[self drawSkidTrailLeft:left top:top right:right bottom:bottom];
	}
	while (nextEmitter < emitters.count) {
		[emitters[nextEmitter++] draw:_batch];
	}
	while (nextLayer < layers.count) {
		[layers[nextLayer++] draw:_batch viewLeft:left viewTop:top viewRight:right viewBottom:bottom];
	}
	while (nextRope < ropes.count) {
		[ropes[nextRope++] draw:_batch];
	}
	BOOL debugAll = _scene.debugAll;
	for (TGTileLayer *layer in layers) {
		if (debugAll || layer.debug) {
			[layer drawDebug:_batch whiteTexture:[_textures whiteTexture]
					viewLeft:left viewTop:top viewRight:right viewBottom:bottom];
		}
	}
	for (TGSprite *s in sprites) {
		if (debugAll || s.debug) {
			[self drawDebugOverlay:s];
		}
	}
	[_batch end];

	// Counters have to be read here, before the screen-space pass calls
	// begin again and resets them — otherwise the HUD would be reporting
	// its own cost back to itself.
	if (measuring) {
		_stats.batchMs = (CACurrentMediaTime() - phaseStart) * 1000.0;
		_stats.drawCalls = maskCalls + _batch.drawCalls + (effectActive ? 1 : 0);
		_stats.textureSwitches = maskSwitches + _batch.textureSwitches;
		_stats.sprites = (int)sprites.count;
		_stats.visibleSprites = visibleSprites;
		_stats.emitters = (int)emitters.count;
		int particles = 0;
		for (TGParticleEmitter *emitter in emitters) {
			particles += MAX(0, emitter.activeParticleCount);
		}
		_stats.particles = particles;
	}

	if (effectActive) {
		[encoder endEncoding];
		pass.colorAttachments[0].texture = target;
		pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
		encoder = [command renderCommandEncoderWithDescriptor:pass];
		if (!encoder) { [_batch setRenderEncoder:nil]; return NO; }
		[_batch setRenderEncoder:encoder];
		[_postEffect finish:effectMode
					  tintR:_scene.effectTintR tintG:_scene.effectTintG tintB:_scene.effectTintB
				  intensity:_scene.effectIntensity time:_effectTime encoder:encoder];
	}

	// Screen-space pass, last of all: drawn any earlier, the glitch shader
	// would smear exactly the numbers the HUD exists to show. A second
	// begin only re-uploads the projection uniform and re-enables
	// blending — the batcher needs no other state.
	TGDebugHud *hud = _scene.hud;
	if (hud.enabled) {
		// The HUD's own font if it was given one, else the scene's built-in
		// pixel font — the same instance createText() falls back to, so
		// there is only ever one copy of that texture.
		TGBitmapFont *hudFont = (hud.font != nil) ? hud.font : [_scene defaultFont];
		[self ensureSheetLoadedOnce:hudFont.sheet];
		// Screen space ignores camera travel, so the parallax terms are 0.
		[_batch begin:_projection screenProjection:_screenProjection
			  originX:left originY:top screenScale:scale
			  travelX:0.0f travelY:0.0f];
		[_batch setScreenSpace:YES];
		[hud draw:_batch texture:[_textures whiteTexture] font:hudFont
	   surfaceWidth:_surfaceWidth surfaceHeight:_surfaceHeight
		screenScale:self.screenScale];
		[_batch end];
	}
	[encoder endEncoding];
	[_batch setRenderEncoder:nil];
	return YES;
}

- (void)recordFrameCpuMs:(double)cpuMs
			   presentMs:(double)presentMs
			   presented:(BOOL)presented
	 commandFailures:(NSUInteger)commandFailures
				interval:(CFTimeInterval)interval
				  target:(CFTimeInterval)target
{
	CFTimeInterval now = CACurrentMediaTime();
	[_stats addFrameCpuMs:cpuMs presentMs:presentMs presented:presented
					  now:now interval:interval target:target];
	[_stats addCommandFailures:commandFailures];
	if ([_stats windowClosed:now]) {
		TGFrameStatsSnapshot snapshot = [_stats closeWindow:now];
		[_scene.hud update:snapshot];
		[self firePerformance:snapshot];
	}
}

/** At most one event per second, and only while JS is listening. */
- (void)firePerformance:(TGFrameStatsSnapshot)s
{
	TiProxy *proxy = _viewProxy;
	if (proxy == nil || ![proxy _hasListeners:@"performance"]) {
		return;
	}
	[proxy fireEvent:@"performance" withObject:@{
		@"fps": @(s.fps),
		@"averageCpuMs": @(s.averageCpuMs),
		@"p95CpuMs": @(s.p95CpuMs),
		@"maxCpuMs": @(s.maxCpuMs),
		@"averageUpdateMs": @(s.averageUpdateMs),
		@"averageTexturePrepareMs": @(s.averageTexturePrepareMs),
		@"averageBatchMs": @(s.averageBatchMs),
		@"averagePresentMs": @(s.averagePresentMs),
		@"droppedFrames": @(s.droppedFrames),
		@"presentFailures": @(s.presentFailures),
		@"sprites": @(s.sprites),
		@"visibleSprites": @(s.visibleSprites),
		@"emitters": @(s.emitters),
		@"particles": @(s.particles),
		@"drawCalls": @(s.drawCalls),
		@"textureSwitches": @(s.textureSwitches),
		@"surfaceWidth": @(_surfaceWidth),
		@"surfaceHeight": @(_surfaceHeight)
	}];
}

- (void)ensureSheetLoadedOnce:(TGSpriteSheet *)sheet
{
	if (sheet == nil || [_preparedSheets containsObject:sheet]) {
		return;
	}
	[_preparedSheets addObject:sheet];
	if (![sheet isReady]) {
		// Tracked as soon as a texture exists — a sheet that uploaded but
		// ended with zero frames (broken atlas) must still be tracked for
		// manager cleanup
		if ([sheet ensureLoaded:_textures]) {
			[_textures track:sheet];
		}
	}
}

/**
 * View culling, twin of SceneRenderer.project: return the geometry if any part of the
 * sprite can land inside the visible rect. A bounding circle around the
 * drawn anchor (parallax and world wrap applied, as the batcher draws it)
 * reaches the farthest corner, so rotation, negative scale and anchor
 * presets need no special case. The glow mask reaches 1.25 x glowBlur px
 * past the quad and pixelSnap moves it by at most 1 px, both added as
 * margin.
 * screenFixed sprites are tested against the surface instead.
 * Conservative by design: a false positive only costs a quad.
 */
- (TGProjection)project:(TGSprite *)s left:(float)left top:(float)top right:(float)right bottom:(float)bottom
{
	if (!s.visible) return (TGProjection){0};
	float opacity = [s effectiveOpacity];
	if (!(opacity > 0)) return (TGProjection){0};
	float width = [s drawWidth], height = [s drawHeight];
	float w = width * fabsf(s.scaleX);
	float h = height * fabsf(s.scaleY);
	float rx = MAX(s.anchorX, 1.0f - s.anchorX) * w;
	float ry = MAX(s.anchorY, 1.0f - s.anchorY) * h;
	float r = sqrtf(rx * rx + ry * ry) + MAX(0.0f, s.glowBlur) * 1.5f + 1.0f;
	if (s.screenFixed) {
		left = 0.0f;
		top = 0.0f;
		right = _surfaceWidth;
		bottom = _surfaceHeight;
	}
	float x = [_batch parallaxX:s];
	float y = [_batch parallaxY:s];
	if (!(x + r >= left && x - r <= right && y + r >= top && y - r <= bottom)) return (TGProjection){0};
	return (TGProjection){ x, y, width, height, opacity };
}

- (void)drawSkidTrailLeft:(float)left top:(float)top right:(float)right bottom:(float)bottom
{
	if (![_scene.skidTrail isEmpty]) {
		[_batch setScreenSpace:NO];
		[_scene.skidTrail draw:_batch whiteTexture:[_textures whiteTexture]
			viewLeft:left viewTop:top viewRight:right viewBottom:bottom];
	}
}

/**
 * Debug visualization: green = collision AABB (with hitboxScale and the
 * per-axis corrections),
 * blue = sprite/touch bounds (rotated), orange dot = anchor point.
 * Drawn after all sprites so overlays sit on top.
 */
- (void)drawDebugOverlay:(TGSprite *)s
{
	[_batch setScreenSpace:s.screenFixed]; // overlay in the sprite's own space
	TGMetalTexture *white = [_textures whiteTexture];
	float t = 1.5f; // half line thickness
	// Parallax sprites render shifted — shift the overlay with the art
	float ox = [_batch parallaxX:s] - s.x;
	float oy = [_batch parallaxY:s] - s.y;

	// Collision shape — green (AABB, or circle for circleHitbox)
	if (s.circleHitbox) {
		float center[2];
		[s hitCenter:center];
		center[0] += ox;
		center[1] += oy;
		float r = [s hitRadius];
		int segments = 20;
		for (int i = 0; i < segments; i++) {
			float a0 = 2.0f * (float)M_PI * i / segments;
			float a1 = 2.0f * (float)M_PI * (i + 1) / segments;
			[_batch drawLine:white
					   fromX:center[0] + r * cosf(a0) y:center[1] + r * sinf(a0)
						 toX:center[0] + r * cosf(a1) y:center[1] + r * sinf(a1)
			   halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
		}
	} else if (s.obbHitbox) {
		// The collision rect as it really sits: turned with the sprite, so
		// the green shape and the blue bounds agree instead of the green one
		// being an oversized square around the art
		[s hitBox:_debugBox];
		float bc = cosf(_debugBox[4]);
		float bs = sinf(_debugBox[4]);
		float hx = _debugBox[2];
		float hy = _debugBox[3];
		for (int i = 0; i < 4; i++) {
			float lx = ((i == 0 || i == 3) ? -hx : hx);
			float ly = ((i < 2) ? -hy : hy);
			_debugCorners[i * 2] = _debugBox[0] + ox + lx * bc - ly * bs;
			_debugCorners[i * 2 + 1] = _debugBox[1] + oy + lx * bs + ly * bc;
		}
		for (int i = 0; i < 4; i++) {
			int j = (i + 1) % 4;
			[_batch drawLine:white
					   fromX:_debugCorners[i * 2] y:_debugCorners[i * 2 + 1]
						 toX:_debugCorners[j * 2] y:_debugCorners[j * 2 + 1]
			   halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
		}
	} else {
		[s computeAABB:_debugAabb];
		float minX = _debugAabb[0] + ox, minY = _debugAabb[1] + oy;
		float maxX = _debugAabb[2] + ox, maxY = _debugAabb[3] + oy;
		[_batch drawLine:white fromX:minX y:minY toX:maxX y:minY halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
		[_batch drawLine:white fromX:maxX y:minY toX:maxX y:maxY halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
		[_batch drawLine:white fromX:maxX y:maxY toX:minX y:maxY halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
		[_batch drawLine:white fromX:minX y:maxY toX:minX y:minY halfThickness:t r:0.2f g:1.0f b:0.4f a:0.9f];
	}

	// Sprite/touch bounds — blue, rotated (differs from AABB when rotated
	// or when any of hitboxScale/hitboxScaleX/hitboxScaleY != 1)
	float w = [s drawWidth];
	float h = [s drawHeight];
	if (w > 0.0f && h > 0.0f) {
		float ax = s.anchorX * w;
		float ay = s.anchorY * h;
		float rad = s.rotation * (float)M_PI / 180.0f;
		float cosr = cosf(rad);
		float sinr = sinf(rad);
		float cx[4];
		float cy[4];
		for (int i = 0; i < 4; i++) {
			float lx = (((i & 1) == 0) ? -ax : w - ax) * s.scaleX;
			float ly = ((i < 2) ? -ay : h - ay) * s.scaleY;
			cx[i] = s.x + ox + lx * cosr - ly * sinr;
			cy[i] = s.y + oy + lx * sinr + ly * cosr;
		}
		[_batch drawLine:white fromX:cx[0] y:cy[0] toX:cx[1] y:cy[1] halfThickness:t r:0.35f g:0.6f b:1.0f a:0.9f];
		[_batch drawLine:white fromX:cx[1] y:cy[1] toX:cx[3] y:cy[3] halfThickness:t r:0.35f g:0.6f b:1.0f a:0.9f];
		[_batch drawLine:white fromX:cx[3] y:cy[3] toX:cx[2] y:cy[2] halfThickness:t r:0.35f g:0.6f b:1.0f a:0.9f];
		[_batch drawLine:white fromX:cx[2] y:cy[2] toX:cx[0] y:cy[0] halfThickness:t r:0.35f g:0.6f b:1.0f a:0.9f];
	}

	// Anchor point — orange dot
	[_batch drawLine:white fromX:s.x + ox - 3.0f y:s.y + oy toX:s.x + ox + 3.0f y:s.y + oy halfThickness:3.0f r:1.0f g:0.6f b:0.0f a:1.0f];
}

@end
