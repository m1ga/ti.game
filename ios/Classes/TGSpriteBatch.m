#import "TGSpriteBatch.h"
#import "TGBitmapFont.h"
#import "TGGlowMaskCache.h"
#import "TGSprite.h"
#import "TGSpriteSheet.h"
#import "TGTextSprite.h"
#import <math.h>

TGBlendMode TGBlendModeFromString(NSString *value)
{
	if ([@"lightAccent" isEqualToString:value]) return TGBlendModeLightAccent;
	if ([@"litBody" isEqualToString:value]) return TGBlendModeLitBody;
	if ([@"litBase" isEqualToString:value]) return TGBlendModeLitBase;
	if ([@"light" isEqualToString:value]) return TGBlendModeLight;
	if ([@"litCover" isEqualToString:value]) return TGBlendModeLitCover;
	if ([@"lit" isEqualToString:value]) return TGBlendModeLit;
	if ([@"add" isEqualToString:value]) {
		return TGBlendModeAdd;
	}
	if ([@"multiply" isEqualToString:value]) {
		return TGBlendModeMultiply;
	}
	if ([@"screen" isEqualToString:value]) {
		return TGBlendModeScreen;
	}
	return TGBlendModeNormal;
}

NSString *TGBlendModeName(TGBlendMode mode)
{
	switch (mode) {
		case TGBlendModeLightAccent: return @"lightAccent";
		case TGBlendModeLitBody: return @"litBody";
		case TGBlendModeLitBase: return @"litBase";
		case TGBlendModeLight: return @"light";
		case TGBlendModeLitCover: return @"litCover";
		case TGBlendModeLit: return @"lit";
		case TGBlendModeAdd:
			return @"add";
		case TGBlendModeMultiply:
			return @"multiply";
		case TGBlendModeScreen:
			return @"screen";
		default:
			return @"normal";
	}
}

static const int kMaxQuads = 1000;
static const int kFloatsPerVertex = 8; // x, y, u, v, r, g, b, a
static const int kVerticesPerQuad = 4;
static const int kIndicesPerQuad = 6;

static inline float snapToPixel(TGSprite *s, float value, float origin, float screenScale)
{
	if (s.screenFixed) {
		return floorf(value + 0.5f); // already surface pixels
	}
	float screenCoordinate = (value - origin) * screenScale;
	return origin + floorf(screenCoordinate + 0.5f) / screenScale;
}

@implementation TGSpriteBatch {
	float *_vertices;
	id<MTLBuffer> _indices;
	int _quadCount;
	TGMetalTexture *_currentTexture;
	TGBlendMode _blendMode;

	TGMetalContext *_context;
	// Glow halos: blurred silhouette masks, built offscreen between
	// frames and cached — one textured quad per glow at draw time.
	TGGlowMaskCache *_glowMasks;
	id<MTLRenderCommandEncoder> _encoder;
	NSMutableArray<id<MTLBuffer>> *_buffers[3];
	NSUInteger _slot, _bufferCursor, _bufferOffset;
	BOOL _silhouette;
	const float *_projection;       // world space (camera + zoom + shake)
	const float *_screenProjection; // surface pixels (screenFixed sprites)
	BOOL _screenSpace;
	float _pixelOriginX;
	float _pixelOriginY;
	float _pixelScale;
	// Camera travel + shake this frame — parallax sprites (scrollFactor
	// != 1) draw offset by the unapplied share of it, which equals
	// scaling the camera translation by scrollFactor without touching
	// the projection (no batch flush per parallax layer).
	float _cameraTravelX;
	float _cameraTravelY;
	BOOL _worldWrapXEnabled;
	float _worldWrapMinX;
	float _worldWrapMaxX;
	float _worldWrapReferenceX;
}

- (void)setWorldWrapX:(BOOL)enabled minX:(float)minX maxX:(float)maxX referenceX:(float)referenceX
{
	_worldWrapXEnabled = enabled && maxX > minX;
	_worldWrapMinX = minX;
	_worldWrapMaxX = maxX;
	_worldWrapReferenceX = referenceX;
}

- (BOOL)worldWrapXEnabled
{
	return _worldWrapXEnabled;
}

- (float)worldWrapMinX
{
	return _worldWrapMinX;
}

- (float)worldWrapWidth
{
	return _worldWrapXEnabled ? _worldWrapMaxX - _worldWrapMinX : 0.0f;
}

- (float)nearestWorldX:(float)x
{
	float width = [self worldWrapWidth];
	return width > 0.0f
		? x + floorf((_worldWrapReferenceX - x) / width + 0.5f) * width : x;
}

- (instancetype)initWithContext:(TGMetalContext *)context
{
	if (self = [super init]) {
		_vertices = malloc(sizeof(float) * kMaxQuads * kVerticesPerQuad * kFloatsPerVertex);
		// Immutable after initialization. All in-flight slots can share the
		// same diagonal without duplicating two vertices per quad.
		_indices = [context.device newBufferWithLength:kMaxQuads * kIndicesPerQuad * sizeof(uint16_t)
			options:MTLResourceStorageModeShared];
		if (!_vertices || !_indices) return nil;
		uint16_t *index = _indices.contents;
		for (int i = 0; i < kMaxQuads * kVerticesPerQuad; i += kVerticesPerQuad) {
			*index++ = i;
			*index++ = i + 1;
			*index++ = i + 2;
			*index++ = i + 1;
			*index++ = i + 3;
			*index++ = i + 2;
		}
		_context = context;
		for (int i = 0; i < 3; i++) _buffers[i] = [NSMutableArray array];
		_glowMasks = [[TGGlowMaskCache alloc] initWithContext:context];
		_currentTexture = nil;
		_pixelScale = 1.0f;
	}
	return self;
}

- (void)dealloc
{
	free(_vertices);
}

- (void)beginFrameWithEncoder:(id<MTLRenderCommandEncoder>)encoder slot:(NSUInteger)slot
{
	NSParameterAssert(slot < 3);
	_slot = slot;
	_bufferCursor = 0;
	_bufferOffset = 0;
	_encoder = encoder;
}

- (void)setRenderEncoder:(id<MTLRenderCommandEncoder>)encoder
{
	_encoder = encoder;
}

- (void)buildGlowMasksWithCommandBuffer:(id<MTLCommandBuffer>)command
{
	[_glowMasks beginFrame:self commandBuffer:command];
}

- (void)renderSilhouette:(TGGlowSilhouette *)key ortho:(const float *)ortho
				 encoder:(id<MTLRenderCommandEncoder>)encoder
{
	TGSpriteSheet *sheet = key.sheet;
	TGMetalTexture *texture = [sheet textureResource];
	_encoder = encoder;
	[self begin:ortho screenProjection:ortho originX:0.0f originY:0.0f screenScale:1.0f
		travelX:0.0f travelY:0.0f];
	[self useSilhouette:YES];
	if ([key.layout isKindOfClass:[TGTextLayout class]]) {
		[self putGlyphQuads:sheet layout:(TGTextLayout *)key.layout texture:texture
						  x:0.0f y:0.0f ax:0.0f ay:0.0f cos:1.0f sin:0.0f sx:1.0f sy:1.0f
						  r:1.0f g:1.0f b:1.0f a:1.0f];
	} else {
		[self ensureCapacity:texture];
		[self putQuadX0:0.0f y0:0.0f u0:key.u0 v0:key.v0
					 x1:key.w y1:0.0f u1:key.u1 v1:key.v0
					 x2:0.0f y2:key.h u2:key.u0 v2:key.v1
					 x3:key.w y3:key.h u3:key.u1 v3:key.v1
					  r:1.0f g:1.0f b:1.0f a:1.0f];
	}
	[self end];
	_encoder = nil;
}

/** The glow mask quad: sprite-local rect [-padX, w+padX] x [-padY,
 *  h+padY] through the sprite transform, mask UVs mirrored for flips.
 *  Switches to the silhouette pipeline and back (two draw calls). */
- (void)putGlowMask:(TGGlowMaskEntry *)mask x:(float)x y:(float)y ax:(float)ax ay:(float)ay
				  w:(float)w h:(float)h cos:(float)cosr sin:(float)sinr sx:(float)sx sy:(float)sy
			  flipX:(BOOL)flipX flipY:(BOOL)flipY r:(float)r g:(float)g b:(float)b a:(float)a
{
	float lx0 = (-mask.padX - ax) * sx, ly0 = (-mask.padY - ay) * sy;
	float lx1 = (w + mask.padX - ax) * sx, ly1 = ly0;
	float lx2 = lx0, ly2 = (h + mask.padY - ay) * sy;
	float lx3 = lx1, ly3 = ly2;
	float u0 = flipX ? 1.0f : 0.0f, u1 = 1.0f - u0;
	float v0 = flipY ? 1.0f : 0.0f, v1 = 1.0f - v0;
	[self useSilhouette:YES];
	[self ensureCapacity:mask.texture];
	[self putQuadX0:x + lx0 * cosr - ly0 * sinr y0:y + lx0 * sinr + ly0 * cosr u0:u0 v0:v0
				 x1:x + lx1 * cosr - ly1 * sinr y1:y + lx1 * sinr + ly1 * cosr u1:u1 v1:v0
				 x2:x + lx2 * cosr - ly2 * sinr y2:y + lx2 * sinr + ly2 * cosr u2:u0 v2:v1
				 x3:x + lx3 * cosr - ly3 * sinr y3:y + lx3 * sinr + ly3 * cosr u3:u1 v3:v1
				  r:r g:g b:b a:a];
	[self useSilhouette:NO];
}

- (void)begin:(const float *)projectionMatrix
	screenProjection:(const float *)screenProjectionMatrix
	 originX:(float)originX
	 originY:(float)originY
	screenScale:(float)screenScale
	 travelX:(float)travelX
	 travelY:(float)travelY
{
	_projection = projectionMatrix;
	_screenProjection = screenProjectionMatrix;
	_screenSpace = NO;
	_pixelOriginX = originX;
	_pixelOriginY = originY;
	_pixelScale = MAX(0.0001f, screenScale);
	[self setCameraTravelX:travelX y:travelY];
	_quadCount = 0;
	_currentTexture = nil;
	_silhouette = NO;
	_blendMode = TGBlendModeNormal;
	_drawCalls = 0;
	_textureSwitches = 0;
}

- (void)setCameraTravelX:(float)x y:(float)y
{
	_cameraTravelX = x;
	_cameraTravelY = y;
}

- (void)setBlendMode:(TGBlendMode)mode
{
	if (mode == TGBlendModeLightAccent && !_maskPass) mode = TGBlendModeLight;
	if (mode == TGBlendModeLitCover && !_maskPass) mode = TGBlendModeLit;
	if (mode == _blendMode) {
		return;
	}
	[self flush];
	_blendMode = mode;
}

- (void)setScreenSpace:(BOOL)fixed
{
	if (fixed == _screenSpace) {
		return;
	}
	[self flush];
	_screenSpace = fixed;

}

- (void)useSilhouette:(BOOL)value
{
	if (_silhouette != value) { [self flush]; _silhouette = value; }
}

- (float)parallaxX:(TGSprite *)s
{
	float x = (!s.screenFixed && s.scrollFactor != 1.0f)
		? s.x + (1.0f - s.scrollFactor) * _cameraTravelX : s.x;
	return (_worldWrapXEnabled && s.wrapWorldX && !s.screenFixed)
		? [self nearestWorldX:x] : x;
}

- (float)parallaxY:(TGSprite *)s
{
	return (!s.screenFixed && s.scrollFactor != 1.0f)
		? s.y + (1.0f - s.scrollFactor) * _cameraTravelY : s.y;
}

- (float)parallaxOffsetX:(float)scrollFactor
{
	return (scrollFactor != 1.0f) ? (1.0f - scrollFactor) * _cameraTravelX : 0.0f;
}

- (float)parallaxOffsetY:(float)scrollFactor
{
	return (scrollFactor != 1.0f) ? (1.0f - scrollFactor) * _cameraTravelY : 0.0f;
}

- (void)ensureCapacity:(TGMetalTexture *)texture
{
	if (texture != _currentTexture) {
		[self flush];
		_currentTexture = texture;
		_textureSwitches++;
	}
	if (_quadCount >= kMaxQuads) {
		[self flush];
	}
}

- (void)draw:(TGSprite *)s
{
	[self draw:s x:[self parallaxX:s] y:[self parallaxY:s]
		 width:[s drawWidth] height:[s drawHeight] opacity:[s effectiveOpacity]];
}

- (void)draw:(TGSprite *)s x:(float)x y:(float)y width:(float)w height:(float)h opacity:(float)opacity
{
	if ([s isKindOfClass:[TGTextSprite class]]) {
		[self drawText:(TGTextSprite *)s x:x y:y opacity:opacity];
		return;
	}
	TGSpriteSheet *sheet = s.sheet;
	if (sheet == nil || ![sheet isReady]) {
		return;
	}
	TGFrame f;
	if (![sheet frame:s.frame into:&f]) {
		return;
	}
	[self setScreenSpace:s.screenFixed];
	[self setBlendMode:s.blendMode];
	[self ensureCapacity:[sheet textureResource]];

	float ax = s.anchorX * w;
	float ay = s.anchorY * h;
	float rad = s.rotation * (float)M_PI / 180.0f;
	float cosr = cosf(rad);
	float sinr = sinf(rad);
	float sx = s.scaleX;
	float sy = s.scaleY;
	float alpha = MAX(0.0f, MIN(1.0f, opacity));
	if (s.pixelSnap) {
		x = snapToPixel(s, x, _pixelOriginX, _pixelScale);
		y = snapToPixel(s, y, _pixelOriginY, _pixelScale);
	}

	// tileRepeat: run the UVs past 1 so GL_REPEAT tiles the texture at
	// its native pixel size instead of stretching it across the sprite
	float u0 = f.u0;
	float v0 = f.v0;
	float u1 = f.u1;
	float v1 = f.v1;
	if (s.tileRepeatX && f.width > 0.0f) {
		u1 = f.u0 + (f.u1 - f.u0) * (w / f.width);
	}
	if (s.tileRepeatY && f.height > 0.0f) {
		v1 = f.v0 + (f.v1 - f.v0) * (h / f.height);
	}
	// The glow mask is keyed on the unflipped rect; flips mirror it
	float ku0 = u0, kv0 = v0, ku1 = u1, kv1 = v1;

	// flip: mirror the texture by swapping the UV range end-for-end
	if (s.flipX) {
		float t = u0;
		u0 = u1;
		u1 = t;
	}
	if (s.flipY) {
		float t = v0;
		v0 = v1;
		v1 = t;
	}

	// Corners in local space relative to the anchor, scaled then rotated
	float lx0 = -ax * sx, ly0 = -ay * sy;             // top-left
	float lx1 = (w - ax) * sx, ly1 = -ay * sy;        // top-right
	float lx2 = -ax * sx, ly2 = (h - ay) * sy;        // bottom-left
	float lx3 = (w - ax) * sx, ly3 = (h - ay) * sy;   // bottom-right

	float x0 = x + lx0 * cosr - ly0 * sinr, y0 = y + lx0 * sinr + ly0 * cosr;
	float x1 = x + lx1 * cosr - ly1 * sinr, y1 = y + lx1 * sinr + ly1 * cosr;
	float x2 = x + lx2 * cosr - ly2 * sinr, y2 = y + lx2 * sinr + ly2 * cosr;
	float x3 = x + lx3 * cosr - ly3 * sinr, y3 = y + lx3 * sinr + ly3 * cosr;

	// Glow: the cached blurred mask, one quad padded past the sprite
	// rect, through the same anchor/scale/rotation as the frame
	float blur = s.glowBlur;
	float glow = MAX(0.0f, MIN(1.0f, s.glowOpacity)) * alpha;
	if (blur > 0.0f && glow > 0.0f) {
		TGGlowMaskEntry *mask = [_glowMasks lookupSheet:sheet layout:nil
													 u0:ku0 v0:kv0 u1:ku1 v1:kv1 w:w h:h
												 sigmaX:TGGlowLocalSigma(blur, sx)
												 sigmaY:TGGlowLocalSigma(blur, sy)];
		if (mask) {
			[self putGlowMask:mask x:x y:y ax:ax ay:ay w:w h:h cos:cosr sin:sinr sx:sx sy:sy
						flipX:s.flipX flipY:s.flipY
							r:s.glowR * glow g:s.glowG * glow b:s.glowB * glow a:glow];
			[self ensureCapacity:[sheet textureResource]];
		}
	}

	[self putQuadX0:x0 y0:y0 u0:u0 v0:v0
				 x1:x1 y1:y1 u1:u1 v1:v0
				 x2:x2 y2:y2 u2:u0 v2:v1
				 x3:x3 y3:y3 u3:u1 v3:v1
				  r:s.tintR * alpha g:s.tintG * alpha b:s.tintB * alpha a:alpha];

	// Flash: the silhouette shader stamps a solid-color copy of the
	// frame on top, fading out as flashRemaining runs down — reads as
	// the whole sprite lighting up (damage), which a multiplicative
	// tint can't do (white tint = no change).
	float flashLeft = s.flashRemaining;
	float flashDuration = s.flashDuration;
	if (flashLeft > 0.0f && flashDuration > 0.0f) {
		float fa = MIN(1.0f, flashLeft / flashDuration) * alpha;
		[self useSilhouette:YES];
		[self ensureCapacity:[sheet textureResource]];
		[self putQuadX0:x0 y0:y0 u0:u0 v0:v0
					 x1:x1 y1:y1 u1:u1 v1:v0
					 x2:x2 y2:y2 u2:u0 v2:v1
					 x3:x3 y3:y3 u3:u1 v3:v1
					  r:s.flashR * fa g:s.flashG * fa b:s.flashB * fa a:fa];
		[self useSilhouette:NO];
	}
}

/**
 * Text: one quad per glyph, transformed by the sprite's anchor, scale
 * and rotation like a single frame would be. All glyphs share the
 * font's texture, so a label is one batch run; the glow mask covers
 * the whole layout and the flash reuses the silhouette shader per glyph.
 */
- (void)drawText:(TGTextSprite *)s x:(float)x y:(float)y opacity:(float)opacity
{
	TGBitmapFont *font = s.font;
	if (font == nil) {
		return;
	}
	TGSpriteSheet *sheet = font.sheet;
	if (sheet == nil || ![sheet isReady]) {
		return;
	}
	TGTextLayout *layout = [s layout];
	if (layout.count == 0) {
		return;
	}
	[self setScreenSpace:s.screenFixed];
	[self setBlendMode:s.blendMode];
	TGMetalTexture *texture = [sheet textureResource];

	float ax = s.anchorX * layout.width;
	float ay = s.anchorY * layout.height;
	float rad = s.rotation * (float)M_PI / 180.0f;
	float cosr = cosf(rad);
	float sinr = sinf(rad);
	float sx = s.scaleX;
	float sy = s.scaleY;
	float alpha = MAX(0.0f, MIN(1.0f, opacity));
	if (s.pixelSnap) {
		x = snapToPixel(s, x, _pixelOriginX, _pixelScale);
		y = snapToPixel(s, y, _pixelOriginY, _pixelScale);
	}

	float blur = s.glowBlur;
	float glow = MAX(0.0f, MIN(1.0f, s.glowOpacity)) * alpha;
	if (blur > 0.0f && glow > 0.0f) {
		TGGlowMaskEntry *mask = [_glowMasks lookupSheet:sheet layout:layout
													 u0:0.0f v0:0.0f u1:0.0f v1:0.0f
													  w:layout.width h:layout.height
												 sigmaX:TGGlowLocalSigma(blur, sx)
												 sigmaY:TGGlowLocalSigma(blur, sy)];
		if (mask) {
			[self putGlowMask:mask x:x y:y ax:ax ay:ay w:layout.width h:layout.height
						  cos:cosr sin:sinr sx:sx sy:sy flipX:NO flipY:NO
							r:s.glowR * glow g:s.glowG * glow b:s.glowB * glow a:glow];
		}
	}

	[self putGlyphQuads:sheet layout:layout texture:texture
					  x:x y:y ax:ax ay:ay cos:cosr sin:sinr sx:sx sy:sy
					  r:s.tintR * alpha g:s.tintG * alpha b:s.tintB * alpha a:alpha];

	float flashLeft = s.flashRemaining;
	float flashDuration = s.flashDuration;
	if (flashLeft > 0.0f && flashDuration > 0.0f) {
		float fa = MIN(1.0f, flashLeft / flashDuration) * alpha;
		[self useSilhouette:YES];
		[self putGlyphQuads:sheet layout:layout texture:texture
						  x:x y:y ax:ax ay:ay cos:cosr sin:sinr sx:sx sy:sy
						  r:s.flashR * fa g:s.flashG * fa b:s.flashB * fa a:fa];
		[self useSilhouette:NO];
	}
}

- (void)putGlyphQuads:(TGSpriteSheet *)sheet layout:(TGTextLayout *)layout
			  texture:(TGMetalTexture *)texture
					x:(float)x y:(float)y ax:(float)ax ay:(float)ay
				  cos:(float)cosr sin:(float)sinr sx:(float)sx sy:(float)sy
					r:(float)r g:(float)g b:(float)b a:(float)a
{
	const float *quads = layout.quads;
	const int *frameIndices = layout.frameIndices;
	for (int i = 0; i < layout.count; i++) {
		TGFrame f;
		if (![sheet frame:frameIndices[i] into:&f]) {
			continue;
		}
		float qx = quads[i * 4];
		float qy = quads[i * 4 + 1];
		float qw = quads[i * 4 + 2];
		float qh = quads[i * 4 + 3];

		// Quarter-texel UV inset: glyph cells sit edge-to-edge in the
		// atlas, and sampling exactly on a cell boundary can round into
		// the neighboring glyph (an underscore's bar showing up as a
		// 1px line over the char below it). The inset keeps every
		// sample inside the cell without shifting any interior texel.
		float insetU = (f.width > 0.0f) ? (f.u1 - f.u0) / f.width * 0.25f : 0.0f;
		float insetV = (f.height > 0.0f) ? (f.v1 - f.v0) / f.height * 0.25f : 0.0f;
		float u0 = f.u0 + insetU;
		float u1 = f.u1 - insetU;
		float v0 = f.v0 + insetV;
		float v1 = f.v1 - insetV;

		float lx0 = (qx - ax) * sx, ly0 = (qy - ay) * sy;             // top-left
		float lx1 = (qx + qw - ax) * sx, ly1 = ly0;                   // top-right
		float lx2 = lx0, ly2 = (qy + qh - ay) * sy;                   // bottom-left
		float lx3 = lx1, ly3 = ly2;                                   // bottom-right

		[self ensureCapacity:texture];
		[self putQuadX0:x + lx0 * cosr - ly0 * sinr y0:y + lx0 * sinr + ly0 * cosr u0:u0 v0:v0
					 x1:x + lx1 * cosr - ly1 * sinr y1:y + lx1 * sinr + ly1 * cosr u1:u1 v1:v0
					 x2:x + lx2 * cosr - ly2 * sinr y2:y + lx2 * sinr + ly2 * cosr u2:u0 v2:v1
					 x3:x + lx3 * cosr - ly3 * sinr y3:y + lx3 * sinr + ly3 * cosr u3:u1 v3:v1
					  r:r g:g b:b a:a];
	}
}

- (void)drawFrame:(TGMetalTexture *)texture frame:(TGFrame)f
			   cx:(float)cx cy:(float)cy
			halfW:(float)halfW halfH:(float)halfH
				r:(float)r g:(float)g b:(float)b a:(float)a
{
	[self ensureCapacity:texture];
	[self putQuadX0:cx - halfW y0:cy - halfH u0:f.u0 v0:f.v0
				 x1:cx + halfW y1:cy - halfH u1:f.u1 v1:f.v0
				 x2:cx - halfW y2:cy + halfH u2:f.u0 v2:f.v1
				 x3:cx + halfW y3:cy + halfH u3:f.u1 v3:f.v1
				  r:r * a g:g * a b:b * a a:a];
}

- (void)drawSegment:(TGMetalTexture *)texture frame:(TGFrame)f
			  fromX:(float)x0 y:(float)y0
				toX:(float)x1 y:(float)y1
		  halfWidth:(float)halfWidth alpha:(float)alpha
{
	[self setBlendMode:TGBlendModeNormal]; // ropes always alpha-blend
	float dx = x1 - x0;
	float dy = y1 - y0;
	float len = sqrtf(dx * dx + dy * dy);
	if (len < 1e-6f) {
		return;
	}
	float nx = -dy / len * halfWidth;
	float ny = dx / len * halfWidth;
	[self ensureCapacity:texture];
	[self putQuadX0:x0 - nx y0:y0 - ny u0:f.u0 v0:f.v0
				 x1:x0 + nx y1:y0 + ny u1:f.u1 v1:f.v0
				 x2:x1 - nx y2:y1 - ny u2:f.u0 v2:f.v1
				 x3:x1 + nx y3:y1 + ny u3:f.u1 v3:f.v1
				  r:alpha g:alpha b:alpha a:alpha];
}

- (void)drawLine:(TGMetalTexture *)texture
		   fromX:(float)x0 y:(float)y0
			 toX:(float)x1 y:(float)y1
   halfThickness:(float)halfThickness
			   r:(float)r g:(float)g b:(float)b a:(float)a
{
	[self setBlendMode:TGBlendModeNormal]; // debug overlays and skid marks always alpha-blend
	float dx = x1 - x0;
	float dy = y1 - y0;
	float len = sqrtf(dx * dx + dy * dy);
	if (len < 1e-6f) {
		dx = 1.0f;
		dy = 0.0f;
		len = 1.0f;
	}
	float nx = -dy / len * halfThickness;
	float ny = dx / len * halfThickness;

	[self ensureCapacity:texture];
	[self putQuadX0:x0 + nx y0:y0 + ny u0:0.5f v0:0.5f
				 x1:x1 + nx y1:y1 + ny u1:0.5f v1:0.5f
				 x2:x0 - nx y2:y0 - ny u2:0.5f v2:0.5f
				 x3:x1 - nx y3:y1 - ny u3:0.5f v3:0.5f
				  r:r * a g:g * a b:b * a a:a];
}

static inline float *putVertex(float *v, float x, float y, float u, float uv,
							   float r, float g, float b, float a)
{
	v[0] = x;
	v[1] = y;
	v[2] = u;
	v[3] = uv;
	v[4] = r;
	v[5] = g;
	v[6] = b;
	v[7] = a;
	return v + 8;
}

/** Corners: top-left, top-right, bottom-left, bottom-right. */
- (void)putQuadX0:(float)x0 y0:(float)y0 u0:(float)u0 v0:(float)v0
			   x1:(float)x1 y1:(float)y1 u1:(float)u1 v1:(float)v1
			   x2:(float)x2 y2:(float)y2 u2:(float)u2 v2:(float)v2
			   x3:(float)x3 y3:(float)y3 u3:(float)u3 v3:(float)v3
				r:(float)r g:(float)g b:(float)b a:(float)a
{
	// The light mask stores coverage, not color: tints, flashes and
	// glows must not leak into its RGB channels.
	if (_maskPass) {
		r = g = b = a;
	}
	// A negative vertex alpha marks the top of the artwork. The vertex
	// shader restores opacity before interpolation. No extra buffer or
	// per-frame uniforms, including for mirrored frames in an atlas.
	BOOL body = _blendMode == TGBlendModeLitBody;
	float top = (body || _blendMode == TGBlendModeLitBase) && v0 < v2 ? -a : a;
	float bottom = (body || _blendMode == TGBlendModeLitBase) && v0 > v2 ? -a : a;
	// Pack the horizontal coordinate outside the [0,1] opacity range.
	float rightTop = body ? (top < 0 ? top - 2 : top + 2) : top;
	float rightBottom = body ? (bottom < 0 ? bottom - 2 : bottom + 2) : bottom;
	float *v = _vertices + _quadCount * kVerticesPerQuad * kFloatsPerVertex;
	v = putVertex(v, x0, y0, u0, v0, r, g, b, top);
	v = putVertex(v, x1, y1, u1, v1, r, g, b, rightTop);
	v = putVertex(v, x2, y2, u2, v2, r, g, b, bottom);
	putVertex(v, x3, y3, u3, v3, r, g, b, rightBottom);
	_quadCount++;
}

- (void)end
{
	[self flush];
}

- (void)flush
{
	if (_quadCount == 0 || _currentTexture == nil || _encoder == nil) {
		_quadCount = 0;
		return;
	}
	int vertexCount = _quadCount * kVerticesPerQuad;

	// Each flush uses separate storage, including the HUD/effect passes.
	// Pools are reused only when this view's slot is no longer in flight.
	const NSUInteger arenaSize = 256 * 1024;
	NSUInteger byteCount = vertexCount * kFloatsPerVertex * sizeof(float);
	if (_bufferOffset + byteCount > arenaSize) {
		_bufferCursor++;
		_bufferOffset = 0;
	}
	id<MTLBuffer> buffer;
	if (_bufferCursor == _buffers[_slot].count) {
		buffer = [_context.device newBufferWithLength:arenaSize options:MTLResourceStorageModeShared];
		if (!buffer) { NSLog(@"[ERROR] ti.game: Metal vertex buffer allocation failed"); _quadCount = 0; return; }
		[_buffers[_slot] addObject:buffer];
	} else { buffer = _buffers[_slot][_bufferCursor]; }
	NSUInteger offset = _bufferOffset;
	_bufferOffset += (byteCount + 255) & ~(NSUInteger)255;
	memcpy((uint8_t *)buffer.contents + offset, _vertices, byteCount);
	TGBlendMode mode = _blendMode;
	if (mode == TGBlendModeLitBase || mode == TGBlendModeLitBody) mode = TGBlendModeLit;
	// White silhouettes store primary coverage in RGB as well as alpha.
	BOOL coverage = _maskPass && mode == TGBlendModeLight;
	if (coverage) mode = TGBlendModeNormal;
	if (mode == TGBlendModeLight || mode == TGBlendModeLit) {
		if (!_lightMask || _silhouette) mode = TGBlendModeNormal;
		else if (mode == TGBlendModeLit) {
			float lighting[] = {_screenProjection[0] * 0.5f, -_screenProjection[5] * 0.5f,
				_blendMode == TGBlendModeLitBase ? 1.0f : _blendMode == TGBlendModeLitBody ? 2.0f : 0.0f, 0.0f};
			[_encoder setFragmentTexture:_lightMask atIndex:1];
			[_encoder setFragmentBytes:lighting length:sizeof(lighting) atIndex:0];
		}
	}
	[_encoder setRenderPipelineState:[_context spritePipelineWithBlend:mode silhouette:(_silhouette || coverage)]];
	[_encoder setVertexBuffer:buffer offset:offset atIndex:0];
	[_encoder setVertexBytes:_screenSpace ? _screenProjection : _projection length:16 * sizeof(float) atIndex:1];
	[_encoder setFragmentTexture:_currentTexture.texture atIndex:0];
	[_encoder setFragmentSamplerState:_currentTexture.sampler atIndex:0];
	[_encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:_quadCount * kIndicesPerQuad
		indexType:MTLIndexTypeUInt16 indexBuffer:_indices indexBufferOffset:0];
	_drawCalls++;
	_quadCount = 0;
}

@end
