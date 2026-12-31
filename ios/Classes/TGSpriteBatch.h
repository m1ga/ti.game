//
//  ti.game — engine (iOS twin of android/src/ti/game/engine/SpriteBatch.java)
//
#import <Foundation/Foundation.h>
#import "TGMetalContext.h"
#import "TGSpriteSheet.h"

@class TGSprite;
@class TGGlowSilhouette;

/** Blend modes, all on premultiplied colors. Sprites/emitters carry one
 *  of these; the batcher flushes once per mode change. */
typedef NS_ENUM(NSInteger, TGBlendMode) {
	TGBlendModeNormal = 0,   // (ONE, ONE_MINUS_SRC_ALPHA)
	TGBlendModeAdd = 1,      // (ONE, ONE) — brighten
	TGBlendModeMultiply = 2, // (DST_COLOR, ONE_MINUS_SRC_ALPHA) — darken
	TGBlendModeScreen = 3,   // (ONE, ONE_MINUS_SRC_COLOR) — soft lighten
	TGBlendModeLight = 4,
	TGBlendModeLit = 5,
	TGBlendModeLitCover = 6,
	TGBlendModeLightAccent = 7,
	TGBlendModeLitBase = 8,
	TGBlendModeLitBody = 9,
};

/** JS-facing name → TGBlendMode; unknown strings = normal. */
TGBlendMode TGBlendModeFromString(NSString *value);

/** TGBlendMode → JS-facing name. */
NSString *TGBlendModeName(TGBlendMode mode);

/**
 * Metal sprite batcher: accumulates quads and issues one draw call per
 * texture change (or when full). Vertices are (x, y, u, v, r, g, b, a) with
 * the color premultiplied; textures are uploaded premultiplied, so blending
 * is (ONE, ONE_MINUS_SRC_ALPHA) and the fragment color is
 * texture * vertexColor. Untextured shapes (debug overlays) draw with the
 * TGTextureManager's 1x1 white texture. Render thread only.
 */
@interface TGSpriteBatch : NSObject

/** Per-frame diagnostics, reset by begin. Read them right after the
 *  scene's end, not at the end of the frame — the screen-space pass calls
 *  begin again and resets them. */
@property (nonatomic, strong) id<MTLTexture> lightMask;
@property (nonatomic, assign) BOOL maskPass;
@property (nonatomic, readonly) int drawCalls;
@property (nonatomic, readonly) int textureSwitches;

/** Borrow immutable pipelines from the shared device context. */
- (instancetype)initWithContext:(TGMetalContext *)context;
/** Reset one slot only after its previous command buffer completed. */
- (void)beginFrameWithEncoder:(id<MTLRenderCommandEncoder>)encoder slot:(NSUInteger)slot;
- (void)setRenderEncoder:(id<MTLRenderCommandEncoder>)encoder;

/** Encodes the glow masks requested last frame and frees idle ones; call
 *  once per frame after beginFrameWithEncoder:slot: and before the scene's
 *  encoder exists (it encodes its own offscreen passes into `command`). */
- (void)buildGlowMasksWithCommandBuffer:(id<MTLCommandBuffer>)command;

/** Offscreen silhouette pass for TGGlowMaskCache: the silhouette's quad(s)
 *  in sprite-local units (origin at the sprite's top-left, unscaled,
 *  unrotated) through the silhouette pipeline in solid white, with the
 *  cache's projection, into `encoder`. Between frames only — it runs its
 *  own begin/end and leaves the batch without an encoder. */
- (void)renderSilhouette:(TGGlowSilhouette *)key ortho:(const float *)ortho
				 encoder:(id<MTLRenderCommandEncoder>)encoder;

- (void)begin:(const float *)projectionMatrix
	screenProjection:(const float *)screenProjectionMatrix
	 originX:(float)originX
	 originY:(float)originY
	screenScale:(float)screenScale
	 travelX:(float)travelX
	 travelY:(float)travelY; // float[16] each, column-major; travel = camera position + shake
- (void)draw:(TGSprite *)sprite;
// Culling already computed the unsnapped position and unscaled dimensions.
- (void)draw:(TGSprite *)sprite x:(float)x y:(float)y width:(float)w height:(float)h opacity:(float)opacity;
- (void)setCameraTravelX:(float)x y:(float)y;

/** Circular draw configuration for this frame. */
- (void)setWorldWrapX:(BOOL)enabled minX:(float)minX maxX:(float)maxX referenceX:(float)referenceX;
- (BOOL)worldWrapXEnabled;
- (float)worldWrapMinX;
- (float)worldWrapWidth;

/** Draw-time position for parallax: only scrollFactor of the camera
 *  travel moves the sprite (identical draw position, no batch flush). */
- (float)parallaxX:(TGSprite *)sprite;
- (float)parallaxY:(TGSprite *)sprite;

/** The same draw-time shift for a world-space layer (tile maps) with
 *  the given scrollFactor; 0 for an ordinary layer. */
- (float)parallaxOffsetX:(float)scrollFactor;
- (float)parallaxOffsetY:(float)scrollFactor;

/** Screen space = the identity projection in surface pixels: screenFixed
 *  sprites (HUDs) ignore camera position, zoom and shake. Flushes the
 *  pending batch on change, like a texture or blend switch. */
- (void)setScreenSpace:(BOOL)fixed;

/** Switches the pipeline for a TGBlendMode (all assume premultiplied
 *  colors): add brightens the backdrop (glows, fire, lasers), multiply
 *  darkens it (shadows, stains), screen lightens it softly without
 *  blowing out to white (fog, soft light). Flushes the pending batch on
 *  change, so mode switches cost one draw call. */
- (void)setBlendMode:(TGBlendMode)mode;

/** Axis-aligned textured quad with a straight-alpha tint color —
 *  the particle path (premultiplied internally, like drawLine). */
- (void)drawFrame:(TGMetalTexture *)texture frame:(TGFrame)f
			   cx:(float)cx cy:(float)cy
			halfW:(float)halfW halfH:(float)halfH
				r:(float)r g:(float)g b:(float)b a:(float)a;

/** Textured quad oriented along a segment (rope links): u runs across
 *  the width, v along the segment. */
- (void)drawSegment:(TGMetalTexture *)texture frame:(TGFrame)f
			  fromX:(float)x0 y:(float)y0
				toX:(float)x1 y:(float)y1
		  halfWidth:(float)halfWidth alpha:(float)alpha;

/** Debug/shape helper: a solid line segment of the given half-thickness,
 *  drawn with `texture` (normally the white texture). Color is
 *  straight-alpha; premultiplied internally. */
- (void)drawLine:(TGMetalTexture *)texture
		   fromX:(float)x0 y:(float)y0
			 toX:(float)x1 y:(float)y1
   halfThickness:(float)halfThickness
			   r:(float)r g:(float)g b:(float)b a:(float)a;

- (void)end;

@end
