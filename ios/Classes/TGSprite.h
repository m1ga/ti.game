//
//  ti.game — engine (iOS twin of android/src/ti/game/engine/Sprite.java)
//
#import <Foundation/Foundation.h>
#import "TGSpriteBatch.h" // TGBlendMode

@interface TGCarDynamics : NSObject {
@public
	double excess, yawBias;
}
@property (atomic, assign) float forwardSpeed;
@property (atomic, assign) float lateralSpeed;
@property (atomic, assign) float wheelSpeed;
@property (atomic, assign) float wheelSlip;
@property (atomic, assign) float driftAngle;
@property (atomic, assign) float tractionUsage;
@property (atomic, assign) float effectiveAcceleration;
@property (atomic, assign) float actualSteering;
@property (atomic, assign) BOOL wheelSpinning;
@property (atomic, assign) BOOL tractionControlActive;
@end

@class TGAnimation;
@class TGPath;
@class TGScene;
@class TGSprite;
@class TGSpriteSheet;
@class TGTween;
@class TiProxy;

@protocol TGSpriteEventListener <NSObject>
- (void)spriteAnimationComplete:(TGSprite *)sprite animationName:(NSString *)animationName;
- (void)spriteTweenComplete:(TGSprite *)sprite;
- (void)spritePathComplete:(TGSprite *)sprite;
- (void)sprite:(TGSprite *)sprite collidedWith:(TGSprite *)other;
- (void)sprite:(TGSprite *)sprite separatedFrom:(TGSprite *)other;
- (void)sprite:(TGSprite *)sprite landedOn:(TGSprite *)solid;
- (void)sprite:(TGSprite *)sprite hitWall:(TGSprite *)solid side:(NSInteger)side;
- (void)sprite:(TGSprite *)sprite solidImpactWith:(TGSprite *)other
		contactX:(float)contactX contactY:(float)contactY
		normalX:(float)normalX normalY:(float)normalY
		   speed:(float)speed restitution:(float)restitution;
@end

/**
 * Native sprite living in the renderer's scene graph. All per-frame state
 * (position, animation, tweens) is owned here so the render loop never has
 * to cross the bridge. The JS-facing TiGameSpriteProxy only writes into
 * this object and receives high-level events back.
 *
 * Coordinate system: top-left origin, y-down, pixels. (x, y) positions the
 * anchor point (default 0.5/0.5 = sprite center). Rotation is in degrees,
 * positive = clockwise on screen.
 *
 * Scalar properties are atomic: written from the main (JS/touch) thread,
 * read every frame from the render thread — the volatile-field pattern of
 * the Android engine.
 */
@interface TGSprite : NSObject

// Transform
@property (atomic, assign) float x;
@property (atomic, assign) float y;
@property (atomic, assign) float width;   // 0 = use sheet frame size
@property (atomic, assign) float height;
@property (atomic, assign) float scaleX;
@property (atomic, assign) float scaleY;
@property (atomic, assign) float rotation; // degrees
@property (atomic, assign) float anchorX;
@property (atomic, assign) float anchorY;
@property (atomic, assign) float opacity;
@property (atomic, assign) BOOL visible;
/** Snap only the rendered anchor to the framebuffer pixel grid. */
@property (atomic, assign) BOOL pixelSnap;
@property (atomic, assign) int zIndex;

// Screen-fixed: (x, y) are surface coordinates and the sprite ignores
// camera position, zoom and shake — HUD scores, buttons, overlays.
// Touch input maps back automatically.
@property (atomic, assign) BOOL screenFixed;

// Parallax: how much camera travel (and shake) moves this sprite —
// 1 = normal world sprite, 0.5 = half-speed background layer, 0 =
// pinned to the view (but still zooming around the view center,
// unlike screenFixed). Affects rendering and touch mapping only;
// x/y, physics and collisions stay in plain world coordinates.
@property (atomic, assign) float scrollFactor;

// Attachment: while attachTarget is set, this sprite is pinned to the
// target natively — each frame, after physics and solid resolution, its
// x/y are driven from the target's final position plus the offset, so a
// name tag or health bar tracks its owner with no per-frame JS. With
// attachRotate the sprite also copies the target's rotation and the
// offset swings around it (turrets, hats). Direct x/y writes, velocity
// and position tweens are overwritten while attached; an active drag
// wins over the attachment, like it does over moving platforms. The
// target's opacity multiplies into attached sprites (attachOpacity),
// so fades cascade down a chain. Removing the target from the scene
// removes its attached sprites too (removeWithAttachmentsLocked).
// Applied by TGScene applyAttachments.
@property (atomic, weak) TGSprite *attachTarget;
@property (atomic, assign) float attachOffsetX;
@property (atomic, assign) float attachOffsetY;
@property (atomic, assign) BOOL attachRotate;
// Inherited opacity: the target's effective opacity, copied by TGScene
// applyAttachments each frame and multiplied with the sprite's own
// opacity wherever it is drawn or hit-tested — a fade on the owner
// fades its tags too, without clobbering their own opacity. 1 while
// not attached (reset on every detach path).
@property (atomic, assign) float attachOpacity;

// Own opacity times the attached target's (chained).
- (float)effectiveOpacity;

// Tint: multiplies the frame's colors (white = art unchanged) — damage
// flashes, team colors, day/night shading. Parsed 0..1 channels.
@property (atomic, assign) float tintR;
@property (atomic, assign) float tintG;
@property (atomic, assign) float tintB;

// Flash: a solid-color overlay on the sprite's silhouette that fades
// out over flashDuration (damage hits, invincibility blinks). Set via
// the proxy's flash(); flashRemaining counts down natively, 0 = off.
@property (atomic, assign) float flashR;
@property (atomic, assign) float flashG;
@property (atomic, assign) float flashB;
@property (atomic, assign) float flashDuration;  // seconds
@property (atomic, assign) float flashRemaining; // seconds

// Blend mode: add for glows/fire/lasers, multiply for shadows/darkening,
// screen for soft light. The batcher flushes once per blend-mode change,
// so group same-blend sprites by zIndex.
@property (atomic, assign) TGBlendMode blendMode;

// Glow: when glowBlur > 0 a tinted, blurred silhouette of the current
// frame draws behind the sprite (selection highlights, power-ups).
// glowBlur is the blur radius in px; color as parsed 0..1 channels.
@property (atomic, assign) float glowBlur;
@property (atomic, assign) float glowOpacity; // halo strength 0..1
@property (atomic, assign) float glowR;
@property (atomic, assign) float glowG;
@property (atomic, assign) float glowB;

// Depth sorting for top-down scenes: within the same zIndex, ySort
// sprites draw in order of their bottom edge (feet/base).
@property (atomic, assign) BOOL ySort;

// Interaction flags
@property (atomic, assign) BOOL draggable;
@property (atomic, assign) BOOL pinchable;
@property (atomic, assign) BOOL rotatable;

// YES while a finger actively drags this sprite (set by the touch
// controller). Constraints like the rope tether yield at the other
// end instead of fighting the finger.
@property (atomic, assign) BOOL dragged;

// NO = invisible to hit-testing: touches pass through to sprites
// underneath (falling blocks over a button, decorative overlays)
@property (atomic, assign) BOOL touchEnabled;

// Tile the sheet frame across the sprite instead of stretching it (per
// axis). Needs a sheet with repeat=YES whose frame spans the texture.
@property (atomic, assign) BOOL tileRepeatX;
@property (atomic, assign) BOOL tileRepeatY;

// Mirror the frame's texture (facing left/right, upside down) without
// touching the transform: position, anchor, physics and hit testing are
// unaffected, unlike a negative scale.
@property (atomic, assign) BOOL flipX;
@property (atomic, assign) BOOL flipY;

// Physics, integrated natively every frame (px/s, px/s^2)
@property (atomic, assign) float velocityX;
@property (atomic, assign) float velocityY;
@property (atomic, assign) float gravity; // applied to velocityY

// Constant horizontal acceleration in px/s², the sibling of `gravity`
// (wind, a conveyor, a sideways pull, a top-down game whose "down" is a
// direction). `gravity` keeps its exact meaning: it is the vertical one,
// not a vector.
@property (atomic, assign) float gravityX;

// Terminal velocity: downward speed (positive y) is capped at this many
// px/s once gravity and damping have been applied; 0 = uncapped, the
// default. Only the fall is capped — a jump or upward thrust keeps its full
// speed — so a platformer can use a strong gravity for a snappy arc without
// the player turning into a bullet on a long drop.
@property (atomic, assign) float maxFallSpeed;

// Newtonian flight (Asteroids-style)
@property (atomic, assign) float angularVelocity; // deg/s
@property (atomic, assign) float thrust;          // px/s^2 along heading
@property (atomic, assign) BOOL wrapAround;

// Opts this world sprite into TGScene.worldWrapX.
@property (atomic, assign) BOOL wrapWorldX;

// Seamless scroll looping: when wrapShift > 0 and x drops below wrapX,
// x jumps right by wrapShift (mirrored for wrapShift < 0 / x > wrapX).
@property (atomic, assign) float wrapX;
@property (atomic, assign) float wrapShift;

// Shrinks the collision AABB around the anchor (1 = full frame).
@property (atomic, assign) float hitboxScale;

// Per-axis corrections multiplied on top of hitboxScale, for art whose useful
// part fills its frame by a different fraction on each axis.
// example/assets/adventurer.png is a 20x44 drawing in a 32x48 frame, so no
// single scale describes him: 0.62 matches his width but ends 7 px above his
// feet, and 0.92 reaches the feet but is 47% wider than he is.
//
// Both default to 1, so a sprite that never sets them is unaffected and 0 keeps
// meaning zero. Ignored by circle hitboxes: a circle has no axes, so its radius
// keeps using hitboxScale alone.
@property (atomic, assign) float hitboxScaleX;
@property (atomic, assign) float hitboxScaleY;

// Swept AABB collision: the sprite's movement this frame is tested as
// a path, not just at the end position, so fast movers (bullets) can't
// tunnel through thin targets or solids between frames. Applies to
// collidesWith events and solidWith blocking; circle hitboxes sweep as
// their bounding box.
@property (atomic, assign) BOOL swept;

// YES = the hitbox is a circle (radius = half the smaller drawn side
// x hitboxScale, centered on the sprite center) — balls, asteroids.
@property (atomic, assign) BOOL circleHitbox;

// Oriented hitbox (hitboxShape: 'rotatedRect'): the collision rect turns
// with the sprite instead of being re-boxed axis-aligned every frame, so a
// tilted platform or a diamond post is hit on its real face and the contact
// normal comes out perpendicular to it. An axis-aligned rect is still the
// default — this only matters once rotation is non-zero.
@property (atomic, assign) BOOL obbHitbox;

// Draws debug overlays; TGScene.debugAll enables it for everyone.
@property (atomic, assign) BOOL debug;

// Collision: this sprite's group tag, and the groups it reports hits with
@property (atomic, copy) NSString *collisionGroup;
@property (atomic, copy) NSSet<NSString *> *collidesWith;
@property (nonatomic, readonly) NSMutableSet<TGSprite *> *colliding; // render thread only

// Solid collision: groups whose AABBs block this sprite's movement
@property (atomic, copy) NSSet<NSString *> *solidWith;
@property (atomic, assign) BOOL onGround;

// Pressed against a solid's side this frame: -1 = wall on the left,
// 1 = wall on the right, 0 = free. Any sideways push-out counts — a
// rect resolved horizontally, or a circle/OBB contact whose normal is
// mostly horizontal. JS reads it as onWallLeft/onWallRight; the
// transition into a wall (or flipping sides) fires 'wallhit'.
@property (atomic, assign) NSInteger wallSide;

// Wall slide: while pressed against a wall, downward velocity is capped
// at this many px/s (0 = off, fall at full speed). Applied by the solid
// resolver right after the wall contact is known.
@property (atomic, assign) float wallSlideSpeed;

// One-way platform: as a solid, this sprite only catches riders
// falling onto its top edge — they jump up through it and are never
// blocked sideways or from below (pass-through floors).
@property (atomic, assign) BOOL oneWay;

// As a solid: how this sprite acts on the bodies that hit it.
//   TGSolidBlock   — immovable wall (the default, and what every solid
//                    did before this existed)
//   TGSolidContain — inward circular boundary: circles matched to it are
//                    kept *inside* its circumference instead of outside
//                    (drums, bowls, lottery cages). Circle-on-circle only.
//   TGSolidPush    — a body in its own right: a matched body and this
//                    one share the separation and exchange momentum along
//                    the contact normal by inverse mass. Circle pairs or OBB pairs.
typedef NS_ENUM(int, TGSolidMode) {
	TGSolidBlock = 0,
	TGSolidContain = 1,
	TGSolidPush = 2
};
@property (atomic, assign) TGSolidMode solidMode;

// Fraction of speed shed per second to the surface (0 = none, the default;
// ~0.6 ≈ a pool ball on felt). Proportional, like the car model's `drag`
// but for ordinary sprites and outside carMode: a fast body sheds a lot and
// a slow one very little, which is what a ball trickling to a halt actually
// looks like. A constant deceleration was tried here instead and stops slow
// bodies dead, which reads as wrong. The trade is that a proportion never
// reaches zero on its own, so a body creeping below a twentieth of a pixel
// per frame is stopped outright rather than left crawling down an asymptote.
@property (atomic, assign) float linearDamping;

// As a solid: whether riders inherit this sprite's per-frame movement
// (moving platforms). Turn off for world-scroll terrain that moves
// while the player is meant to stay put (endless runners — the skate
// demo's raised road).
@property (atomic, assign) BOOL carryRiders;

// How far update: moved this sprite this frame (velocity, tweens,
// idle wobble — wrap teleports excluded). The solid resolver applies
// the ground's delta to its rider, so moving platforms carry.
// Render thread only.
@property (atomic, assign) float frameDeltaX;
@property (atomic, assign) float frameDeltaY;

// Broadphase bookkeeping (render thread only): position in the scene's
// per-frame tagged list, and the stamp of the last query that returned
// this sprite as a candidate (see TGBroadphase).
@property (nonatomic, assign) NSInteger taggedIndex;
@property (nonatomic, assign) int broadphaseStamp;

// Velocity contributed during update: by carMode/thrust/gravity/damping,
// captured before position integration. Render thread only.
@property (atomic, assign) float frameAccelX;
@property (atomic, assign) float frameAccelY;

// Complete the low-speed damping decision after scene solid resolution.
- (void)finishDamping;

// The solid this sprite stood on last frame (render thread only).
@property (atomic, weak) TGSprite *groundSprite;

// The solid this sprite was pressed against last frame, nil for a
// tile-layer wall (render thread only).
@property (atomic, weak) TGSprite *wallSprite;

// Bounciness against solids: 0 = stop dead, 0..1 = reflect with damping
@property (atomic, assign) float restitution;

// Weight of a `solidMode: 'push'` body, relative to its partner's. Only the
// ratio matters: separation and the exchanged impulse are shared by inverse
// mass, so a 2 that runs into a resting 1 keeps a third of its speed and
// sends the 1 off at four thirds of it, and two equal masses swap exactly as
// they did when every body weighed the same. Ignored everywhere else — walls
// and `'contain'` boundaries are immovable whatever the mover weighs. Always
// positive; the proxy rejects 0.
@property (atomic, assign) float mass;

// Discrete physical solid-response event. The proxy maintains the listener
// flag; per-other gates are allocated lazily and touched only by the render
// thread.
@property (atomic, assign) float impactThreshold;
@property (atomic, assign) BOOL solidImpactListening;

/** Proxy listener hook; a last-listener removal marks the gate map stale. */
- (void)updateSolidImpactListening:(BOOL)listening;
/** Marks the gate map stale without touching it from the calling thread. */
- (void)markImpactGatesStale;
/** The current owning render thread consumes a pending cleanup. */
- (void)consumeImpactGatesStaleForScene:(TGScene *)scene;
/** Updates the temporal separation gate for one pair. */
- (BOOL)shouldEmitSolidImpactWith:(TGSprite *)other
						 speed:(float)speed
				   physicsTime:(NSTimeInterval)physicsTime
						 scene:(TGScene *)scene;

// Top-down car physics (carMode = YES)
@property (atomic, strong) TGCarDynamics *dynamics;
@property (atomic, assign) float maxLongitudinalAcceleration;
@property (atomic, assign) float brakePower;
@property (atomic, assign) float steeringResponse;
@property (atomic, assign) BOOL tractionControl;
@property (atomic, assign) float counterSteerAssist;
@property (atomic, assign) BOOL carMode;
@property (atomic, copy) NSArray<NSNumber *> *wheelContacts;
@property (nonatomic, assign) float contactYaw;
@property (atomic, assign) float throttle;    // -1 (brake/reverse) .. 1 (gas)
@property (atomic, assign) float steering;    // -1 (left) .. 1 (right)
@property (atomic, assign) float enginePower; // forward acceleration, px/s^2
@property (atomic, assign) float maxSpeed;    // px/s (reverse caps at 40%)
@property (atomic, assign) float turnRate;    // deg/s at full steering and speed
@property (atomic, assign) float wheelbase;   // axle spacing in px, 0 keeps turnRate steering
@property (atomic, assign) float maxSteeringAngle; // front wheel angle in degrees at full lock
@property (atomic, assign) float maxLateralAcceleration; // px/s^2, 0 disables the wheelbase cornering limit
@property (atomic, assign) float grip;        // lateral friction, 1/s — lower = more drift
@property (atomic, assign) float drag;        // longitudinal friction, 1/s
// Optional instrumentation only. Replace the whole array, never mutate it.
@property (atomic, copy) NSArray<NSNumber *> *gearSpeeds;
@property (atomic, assign) NSInteger gear;
@property (atomic, assign) int engineRpm;

// Idle wobble
@property (atomic, assign) BOOL idleAnimation;
@property (atomic, assign) float idleRotation;
@property (atomic, assign) float idleMovement;
@property (atomic, assign) float idleSpeed;

// Skid marks
@property (atomic, assign) BOOL skidMarks;
@property (atomic, assign) float skidThreshold;
@property (atomic, assign) BOOL drifting;  // read-only state for JS

// Sprite sheet / animation
@property (atomic, strong) TGSpriteSheet *sheet;
@property (atomic, assign) int frame;

// Path following (followPath): a precomputed polyline walked at
// constant speed each frame; nil = not following. The walk happens in
// update:, so path movement counts into frameDelta (path platforms
// carry riders) and composes with idle wobble like any other motion.
@property (atomic, strong) TGPath *path;

// Set by TGScene add/remove; lets property setters mark z-order dirty
@property (atomic, weak) TGScene *scene;

// Back-references for firing events. The proxy owns the sprite strongly.
@property (atomic, weak) TiProxy *proxy;
@property (atomic, weak) id<TGSpriteEventListener> eventListener;

- (float)drawWidth;
- (float)drawHeight;

- (void)addAnimation:(TGAnimation *)animation named:(NSString *)name;
- (BOOL)play:(NSString *)name;
/** Plays `name` now and queues `chain` names to auto-play as each
 *  non-looping animation finishes — a looping animation never
 *  finishes, so it ends the chain. Replaces any previous queue. */
- (BOOL)play:(NSString *)name then:(NSArray<NSString *> *)chain;
- (void)stopAnimation;
- (NSString *)currentAnimationName;

- (void)addTween:(TGTween *)tween;
- (void)clearTweens;
/** Drops only x/y tweens — used when a drag starts, so scale/rotation
 *  effects (e.g. pick-up scale-up) keep running during the drag. */
- (void)clearPositionTweens;

/** Called once per frame from the render thread with the delta in seconds. */
- (void)update:(float)dt;

/** World-space axis-aligned bounding box: out = {minX, minY, maxX, maxY}. */
/** Oriented hitbox: out = {centerX, centerY, halfWidth, halfHeight,
 *  rotationRadians} — the same rect computeAABB boxes, kept turned. */
- (void)hitBox:(float *)out;

- (void)computeAABB:(float *)out;

/** Collision radius for circle hitboxes. */
- (float)hitRadius;

/** World position of the sprite's geometric center: out = {x, y}. */
- (void)hitCenter:(float *)out;

/** Hit test in world coordinates, respecting rotation, scale and anchor. */
- (BOOL)hitTestX:(float)px y:(float)py;
/** Surface pixels for screenFixed, world coordinates for other sprites. */
- (BOOL)hitTestPointX:(float)px y:(float)py;

@end
