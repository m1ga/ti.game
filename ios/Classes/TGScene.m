#import "TGScene.h"
#import "TGDebugHud.h"
#import "TGFrameStats.h"
#import "TGParticleEmitter.h"
#import "TGPathfinder.h"
#import "TGRope.h"
#import "TGSkidTrail.h"
#import "TGSprite.h"
#import "TGTextSprite.h"
#import "TGTileLayer.h"
#import "TGBitmapFont.h"
#import "TGBroadphase.h"
#import "TGDefaultFont.h"
#import "TGEasing.h"
#import <float.h>
#import <math.h>

// Allowed penetration, in pixels. A body resting on a solid is pulled into
// it by gravity every frame — at 1400 px/s² and 60 fps that is 0.39 px of
// sink — and shoving it back out in full, 60 times a second, is what makes
// a settled pile tremble. Overlaps under this are left alone; the closing
// velocity is still cancelled, so the sink can never grow past it. Big
// enough to swallow a frame of gravity, small enough to stay invisible.
static const float TGSlop = 0.5f;

// Floor for `mass` in the push resolver, so a stray 0 never divides by zero
// (the proxy already refuses non-positive values).
static const float TGMinMass = 1e-3f;

// Contact bits reported by the tile resolvers (twin of Scene.CONTACT_*)
static const NSInteger TGContactGround = 1;
static const NSInteger TGContactWallLeft = 2;
static const NSInteger TGContactWallRight = 4;

/** -1 / 1 for a wall-left / wall-right bit, else 0. */
static NSInteger TGWallFromContact(NSInteger contact)
{
	return (contact & TGContactWallLeft) ? -1 : (contact & TGContactWallRight) ? 1 : 0;
}

/** Side of a wall from a contact normal: mostly horizontal normals
 *  pushing left mean the wall is on the right, and vice versa. */
static NSInteger TGWallFromNormal(float nx)
{
	return (nx < -0.7f) ? 1 : (nx > 0.7f) ? -1 : 0;
}

/**
 * Publishes this frame's ground/wall contacts on the sprite and fires
 * land / wallhit on the transitions (first touch, or flipping walls).
 * Twin of Scene.finishContacts.
 */
static void TGFinishContacts(TGSprite *s, BOOL wasOnGround, BOOL grounded, TGSprite *groundedOn,
							 NSInteger wasWall, NSInteger wall, TGSprite *wallOn)
{
	s.onGround = grounded;
	s.groundSprite = grounded ? groundedOn : nil;
	s.wallSide = wall;
	s.wallSprite = (wall != 0) ? wallOn : nil;
	float slide = s.wallSlideSpeed;
	if (wall != 0 && slide > 0.0f && s.velocityY > slide) {
		s.velocityY = slide; // wall slide: cling and drift down slowly
	}
	id<TGSpriteEventListener> listener = s.eventListener;
	if (listener == nil) {
		return;
	}
	if (grounded && !wasOnGround) {
		[listener sprite:s landedOn:groundedOn];
	}
	if (wall != 0 && wall != wasWall) {
		[listener sprite:s hitWall:wallOn side:wall];
	}
}

static float bottomEdge(TGSprite *s)
{
	return s.y + [s drawHeight] * fabsf(s.scaleY) * (1.0f - s.anchorY);
}

/** One game-clock timer (twin of Scene.GameTimer). */
@interface TGGameTimer : NSObject
@property (nonatomic, assign) int timerId;
@property (nonatomic, assign) float interval; // seconds, game time
@property (nonatomic, assign) BOOL repeats;
@property (nonatomic, assign) float remaining;
@end

@implementation TGGameTimer
@end

static const int TGTrackLimit = 24000;
// A split puts the next segment's first sample exactly on the line, where
// rounding can make it cross again. Callers poll from their last crossing.
static const double TGMinCrossingGap = 1.0; // ms after `since`

static double TGMotionAngle(double a, double b, double t)
{
	double turn = fmod(b - a, 360.0);
	if (turn > 180) turn -= 360;
	if (turn < -180) turn += 360;
	return a + turn * t;
}

// TGM2: 8 byte header, then little-endian poses. All supported Apple
// architectures are little-endian. Never persist pointers or control inputs.
typedef struct {
	double time;
	float x, y, angle;
	int32_t z;
} TGRecordedPose;
_Static_assert(sizeof(TGRecordedPose) == 24, "Invalid TGM2 layout");
static const uint32_t TGTrackMagic = 0x324d4754;

static uint32_t TGTrackChecksum(NSData *data)
{
	const uint8_t *bytes = data.bytes;
	uint32_t h = 0x811c9dc5;
	for (NSUInteger i = 8; i < data.length; i++) h = (h ^ bytes[i]) * 0x01000193;
	return h;
}

static TGRecordedPose TGInterpolatePose(TGRecordedPose a, TGRecordedPose b, double time)
{
	if (time >= b.time) return b;
	if (time <= a.time) return a;
	double t = (time - a.time) / (b.time - a.time);
	return (TGRecordedPose){ time, a.x + ((double)b.x - a.x) * t,
		a.y + ((double)b.y - a.y) * t, TGMotionAngle(a.angle, b.angle, t), a.z };
}

static BOOL TGApplyPose(TGSprite *target, TGRecordedPose p, int offset)
{
	target.x = p.x;
	target.y = p.y;
	target.rotation = p.angle;
	int z = (int)((int64_t)p.z + offset);
	BOOL changed = target.zIndex != z;
	if (changed) target.zIndex = z;
	return changed;
}

static BOOL TGCanReplay(id scene, TGSprite *source, TGSprite *target)
{
	return target != source && target.scene == scene && !target.carMode && !target.collisionGroup && !target.attachTarget;
}

// One bounded take. Only the scene writes samples, after collision resolution.
// The optional comparison observes the live source and the visual copy together.
typedef struct {
	double time;
	float x, y, angle, vx, vy, steering, throttle;
	int z;
} TGMotionPoint;

typedef struct {
	TGMotionPoint live;
	float x, y, angle;
	int z;
	BOOL shown;
} TGMotionComparison;

@interface TGMotionCapture : NSObject {
@public
	TGSprite *source, *target;
	TGMotionPoint *points;
	TGMotionComparison *comparison;
	int capacity, count, observed, cursor, zOffset;
	double origin, playback;
	BOOL overflow;
}
- (BOOL)step:(double)now;
- (NSString *)trace;
@end

@implementation TGMotionCapture
- (void)dealloc
{
	free(points);
	free(comparison);
}

- (BOOL)step:(double)now
{
	if (overflow) return NO;
	if (!count) origin = now;
	TGMotionPoint live = { now - origin, source.x, source.y, source.rotation,
		source.velocityX, source.velocityY, source.steering, source.throttle, source.zIndex };
	if (!observed) {
		if (count == capacity) {
			overflow = YES;
			return NO;
		}
		points[count++] = live;
		if (!target) return NO;
		playback = now; // The finish and the start of the comparison share one step.
	}
	if (observed == capacity) {
		overflow = YES;
		target.visible = NO;
		return NO;
	}
	live.time = now - playback;
	BOOL reordered = NO;
	BOOL shown = live.time <= points[count - 1].time;
	if (shown) {
		while (cursor + 1 < count && points[cursor + 1].time <= live.time) cursor++;
		TGMotionPoint a = points[cursor], b = points[MIN(cursor + 1, count - 1)];
		TGRecordedPose pose = TGInterpolatePose((TGRecordedPose){ a.time, a.x, a.y, a.angle, a.z },
			(TGRecordedPose){ b.time, b.x, b.y, b.angle, b.z }, live.time);
		reordered = TGApplyPose(target, pose, zOffset);
	}
	target.visible = shown;
	comparison[observed++] = (TGMotionComparison){ live, target.x, target.y, target.rotation, target.zIndex, shown };
	return reordered;
}

// Only called on the requesting thread after detaching the take from the scene.
- (NSString *)trace
{
	NSMutableString *text = [NSMutableString stringWithString:@"pass,ms,x,y,degrees,vx,vy,steering,throttle,z,copyX,copyY,copyDegrees,copyZ\n"];
	for (int i = 0; i < count + observed; i++) {
		TGMotionComparison *row = i < count ? NULL : comparison + (i - count);
		TGMotionPoint p = row ? row->live : points[i];
		[text appendFormat:@"%d,%.6f,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d", row ? 2 : 1,
			p.time * 1000, p.x, p.y, p.angle, p.vx, p.vy, p.steering, p.throttle, p.z];
		if (row && row->shown) {
			[text appendFormat:@",%.9g,%.9g,%.9g,%d\n", row->x, row->y, row->angle, row->z];
		} else {
			[text appendString:@",,,,\n"];
		}
	}
	return text;
}
@end

@interface TGMotionTrack : NSObject {
@public
	TGSprite *source, *target;
	TGRecordedPose *live;
	NSData *replay;
	int capacity, count, cursor, offset;
	double now, origin;
	BOOL overflow;
}
- (void)sample;
- (void)hide;
- (BOOL)step:(float)dt;
- (NSMutableData *)split:(double)time keep:(BOOL)keep;
@end

@implementation TGMotionTrack
- (void)dealloc
{
	free(live);
}

- (void)sample
{
	if (count == capacity) {
		int drop = count / 2;
		count -= drop;
		memmove(live, live + drop, count * sizeof(*live));
		overflow = YES;
	}
	live[count++] = (TGRecordedPose){ now, source.x, source.y, source.rotation, source.zIndex };
}

- (void)hide
{
	if (target.scene == source.scene) target.visible = NO;
	target = nil;
	replay = nil;
}

- (BOOL)step:(float)dt
{
	now += dt * 1000.0;
	[self sample];
	if (!target) return NO;
	double time = now - origin;
	const TGRecordedPose *poses = (const TGRecordedPose *)((const uint8_t *)replay.bytes + 8);
	int last = (int)((replay.length - 8) / sizeof(*poses)) - 1;
	if (time > poses[last].time) {
		[self hide];
		return NO;
	}
	while (cursor < last && poses[cursor+1].time <= time) cursor++;
	TGRecordedPose p = TGInterpolatePose(poses[cursor], poses[MIN(cursor + 1, last)], time);
	BOOL changed = TGApplyPose(target, p, offset);
	target.visible = YES;
	return changed;
}

- (NSMutableData *)split:(double)time keep:(BOOL)keep
{
	if (!(time > live[0].time && time <= now)) return nil;
	int b = 1;
	while (live[b].time < time) b++;
	TGRecordedPose boundary = TGInterpolatePose(live[b-1], live[b], time);
	NSMutableData *sealed = nil;
	if (keep && !overflow) {
		sealed = [NSMutableData dataWithLength:8 + (b + 1) * sizeof(*live)];
		TGRecordedPose *poses = (TGRecordedPose *)((uint8_t *)sealed.mutableBytes + 8);
		memcpy(poses, live, b * sizeof(*live));
		poses[b] = boundary;
		for (int i = 0; i <= b; i++) poses[i].time -= origin;
	}
	// Preserve frames already simulated after the boundary.
	if (live[b].time == time) b++;
	memmove(live + 1, live + b, (count - b) * sizeof(*live));
	live[0] = boundary;
	count = 1 + count - b;
	origin = time;
	overflow = NO;
	[self hide];
	return sealed;
}
@end

@interface TGScene ()
@property (atomic, strong) TGMotionTrack *motionTrack;
@property (atomic, strong) TGMotionCapture *motion;
@end

@implementation TGScene {
	NSMutableArray<TGSprite *> *_sprites;
	NSMutableArray<TGParticleEmitter *> *_emitters; // guarded by @synchronized(_sprites)
	NSMutableArray<TGRope *> *_ropes;               // guarded by @synchronized(_sprites)
	NSMutableArray<TGTileLayer *> *_tileLayers;     // guarded by @synchronized(_sprites)
	NSTimeInterval _physicsTime;

	// Camera shake, requested from any thread, animated on the render thread
	volatile float _pendingShakeStrength;
	volatile float _pendingShakeDuration;
	float _shakeStrength, _shakeDuration, _shakeRemaining, _shakeTime;

	// Follow look-ahead lead (render thread only)
	float _leadX, _leadY;
	__weak TGSprite *_lastFollowTarget;

	// Native camera zoom: requested from any thread, animated on the render
	// thread on the game clock. A direct cameraScale write cancels it.
	volatile BOOL _zoomRequested;
	volatile BOOL _zoomCancelRequested;
	volatile float _zoomRequestScale;
	volatile float _zoomRequestDuration;
	NSString *_zoomRequestEasing; // guarded by @synchronized(self)
	BOOL _zoomActive;             // render thread, as are the rest
	float _zoomFromScale, _zoomToScale, _zoomLength;
	double _zoomElapsed;
	NSString *_zoomCurve;
	BOOL _zOrderDirty;   // guarded by @synchronized(_sprites)
	BOOL _hasYSort;      // guarded by @synchronized(_sprites)
	NSArray<TGSprite *> *_snapshotCache; // guarded by @synchronized(_sprites)
	TGBitmapFont *_defaultFont;             // guarded by @synchronized(self)
	float _aabbA[4];
	float _aabbB[4];
	float _centerA[2];
	float _centerB[2];
	float _boxA[5];   // oriented hitbox: cx, cy, hx, hy, radians
	float _boxB[5];
	float _satAxes[8];
	float _contact[3]; // nx, ny, penetration
	float _impactPoint[2];
	float _impactBox[5];
	float _impactAabb[4];

	float _sweptResult[2]; // entry time in 0..1, entry axis (0 = x, 1 = y)

	// Per-frame scratch (render thread only): the sprites that can take part
	// in a collision at all, and the grid index over them (see TGBroadphase)
	NSMutableArray<TGSprite *> *_tagged;
	TGBroadphase *_broadphase;

	NSMutableArray<TGGameTimer *> *_timers; // guarded by @synchronized(_timers)
	int _nextTimerId;                       // guarded by @synchronized(_timers)
}

- (instancetype)init
{
	if (self = [super init]) {
		_sprites = [NSMutableArray array];
		_emitters = [NSMutableArray array];
		_ropes = [NSMutableArray array];
		_tileLayers = [NSMutableArray array];
		_tagged = [NSMutableArray array];
		_broadphase = [[TGBroadphase alloc] init];
		_skidTrail = [[TGSkidTrail alloc] init];
		_hud = [[TGDebugHud alloc] init];
		_stats = [[TGFrameStats alloc] init];
		_effectTintR = 1.0f;
		_effectTintG = 1.0f;
		_effectTintB = 1.0f;
		_effectIntensity = 1.0f;
		_cameraScale = 1.0f;
		_timeScale = 1.0f;
		_followTopFraction = 0.33f;
		_followBottomFraction = 0.7f;
		_followLeftFraction = -1.0f;
		_followRightFraction = 0.65f;
		_followLookAheadSmoothing = 0.08f;
		_pendingShakeStrength = -1.0f;
		_bgAlpha = 1.0f;
		_timers = [NSMutableArray array];
		_nextTimerId = 1;
	}
	return self;
}

// --- Game-clock timers --------------------------------------------------

- (int)addTimer:(float)seconds repeats:(BOOL)repeats
{
	@synchronized (_timers) {
		TGGameTimer *timer = [[TGGameTimer alloc] init];
		timer.timerId = _nextTimerId++;
		timer.interval = MAX(0.001f, seconds);
		timer.repeats = repeats;
		timer.remaining = timer.interval;
		[_timers addObject:timer];
		return timer.timerId;
	}
}

- (void)cancelTimer:(int)timerId
{
	@synchronized (_timers) {
		for (TGGameTimer *timer in _timers) {
			if (timer.timerId == timerId) {
				[_timers removeObject:timer];
				return;
			}
		}
	}
}

/** Ticks timers with scaled dt; fires the listener outside the lock. */
- (void)updateTimers:(float)dt
{
	if (dt <= 0.0f) {
		return; // frozen (timeScale 0) — game time stands still
	}
	NSMutableArray<TGGameTimer *> *fired = nil;
	@synchronized (_timers) {
		for (NSUInteger i = 0; i < _timers.count; ) {
			TGGameTimer *timer = _timers[i];
			timer.remaining -= dt;
			if (timer.remaining <= 0.0f) {
				if (fired == nil) {
					fired = [NSMutableArray array];
				}
				[fired addObject:timer];
				if (timer.repeats) {
					// at most one fire per frame; after a long stall,
					// restart the interval instead of bursting
					timer.remaining += timer.interval;
					if (timer.remaining < 0.0f) {
						timer.remaining = timer.interval;
					}
					i++;
				} else {
					[_timers removeObjectAtIndex:i];
				}
			} else {
				i++;
			}
		}
	}
	id<TGSceneTimerListener> listener = self.timerListener;
	if (fired != nil && listener != nil) {
		for (TGGameTimer *timer in fired) {
			[listener onTimer:timer.timerId repeats:timer.repeats];
		}
	}
}

- (void)recomputeYSort
{
	@synchronized (_sprites) {
		for (TGSprite *s in _sprites) {
			if (s.ySort) {
				_hasYSort = YES;
				return;
			}
		}
		_hasYSort = NO;
	}
}

// This scene's built-in pixel font, shared by every default-font text
// sprite in the view — one instance per scene, because the font's GL
// texture belongs to this view's context (a global one would go stale
// when another GameView creates its own context).
- (TGBitmapFont *)defaultFont
{
	@synchronized (self) {
		if (_defaultFont == nil) {
			_defaultFont = [TGDefaultFont makeFont];
		}
		return _defaultFont;
	}
}

- (void)resolveTextFont:(TGSprite *)sprite
{
	if ([sprite isKindOfClass:[TGTextSprite class]] && ((TGTextSprite *)sprite).usesDefaultFont) {
		[(TGTextSprite *)sprite setTextFont:[self defaultFont]];
	}
}

- (void)add:(TGSprite *)sprite
{
	if (sprite == nil) {
		return;
	}
	@synchronized (_sprites) {
		if (![_sprites containsObject:sprite]) {
			[_sprites addObject:sprite];
			sprite.scene = self;
			[self resolveTextFont:sprite];
			_zOrderDirty = YES;
			_snapshotCache = nil;
			if (sprite.ySort) {
				_hasYSort = YES;
			}
		}
	}
}

- (void)addSprites:(NSArray<TGSprite *> *)sprites
		  emitters:(NSArray<TGParticleEmitter *> *)emitters
			 ropes:(NSArray<TGRope *> *)ropes
			layers:(NSArray<TGTileLayer *> *)layers
{
	@synchronized (_sprites) {
		BOOL spritesAdded = NO;
		for (TGSprite *sprite in sprites) {
			if (sprite != nil && ![_sprites containsObject:sprite]) {
				[_sprites addObject:sprite];
				sprite.scene = self;
				[self resolveTextFont:sprite];
				spritesAdded = YES;
				if (sprite.ySort) {
					_hasYSort = YES;
				}
			}
		}
		for (TGParticleEmitter *emitter in emitters) {
			if (emitter != nil && ![_emitters containsObject:emitter]) {
				[_emitters addObject:emitter];
			}
		}
		for (TGRope *rope in ropes) {
			if (rope != nil && ![_ropes containsObject:rope]) {
				[_ropes addObject:rope];
			}
		}
		for (TGTileLayer *layer in layers) {
			if (layer != nil && ![_tileLayers containsObject:layer]) {
				[_tileLayers addObject:layer];
			}
		}
		if (spritesAdded) {
			_zOrderDirty = YES;
			_snapshotCache = nil;
		}
	}
}

- (void)remove:(TGSprite *)sprite
{
	if (sprite == nil) {
		return;
	}
	@synchronized (_sprites) {
		[self removeWithAttachmentsLocked:sprite];
	}
}

// Removes a sprite and, recursively, every sprite attached to it — a
// name tag or health bar never outlives its owner, and a chain (a hat
// on the tag) goes with it. Cycle-safe: a sprite no longer in the list
// is skipped. Caller holds the _sprites lock.
- (void)removeWithAttachmentsLocked:(TGSprite *)sprite
{
	if (![_sprites containsObject:sprite]) {
		return;
	}
	[_sprites removeObjectIdenticalTo:sprite];
	if (self.followTarget == sprite) {
		self.followTarget = nil; // the camera must not chase (or retain) a sprite that left
	}
	// Detach before a removed sprite can be reused, even while paused.
	TGMotionTrack *track = self.motionTrack;
	if (track && track->source == sprite) [self endMotionTrack];
	else if (track && track->target == sprite) [track hide];
	TGMotionCapture *take = self.motion;
	if (take && (take->source == sprite || take->target == sprite)) [self endMotionCapture:NO];
	[sprite markImpactGatesStale];
	sprite.scene = nil;
	sprite.attachTarget = nil;
	sprite.attachOpacity = 1.0f;
	_snapshotCache = nil;
	NSMutableArray<TGSprite *> *attached = nil;
	for (TGSprite *s in _sprites) {
		if (s.attachTarget == sprite) {
			if (attached == nil) {
				attached = [NSMutableArray array];
			}
			[attached addObject:s];
		}
	}
	for (TGSprite *s in attached) {
		[self removeWithAttachmentsLocked:s];
	}
}

- (BOOL)beginMotionTrack:(TGSprite *)sprite capacity:(int)capacity
{
	if (!sprite || capacity < 2 || capacity > TGTrackLimit) return NO;
	TGMotionTrack *track = [TGMotionTrack new];
	track->source = sprite;
	track->capacity = capacity;
	track->live = calloc(capacity, sizeof(TGRecordedPose));
	if (!track->live) return NO;
	@synchronized (_sprites) {
		if (self.motion || self.motionTrack || sprite.scene != self) return NO;
		[track sample];
		self.motionTrack = track;
		return YES;
	}
}

- (double)motionTrackTime
{
	@synchronized (_sprites) {
		TGMotionTrack *track = self.motionTrack;
		return track ? track->now : -1;
	}
}

- (double)motionCrossing:(double)x y:(double)y dx:(double)dx dy:(double)dy radius:(double)radius since:(double)since
{
	@synchronized (_sprites) {
		TGMotionTrack *track = self.motionTrack;
		if (!track) return -1;
		for (int i = track->count - 1; i > 0 && track->live[i].time >= since; i--) {
			TGRecordedPose a = track->live[i-1], b = track->live[i];
			double p = (a.x - x) * dx + (a.y - y) * dy;
			double q = (b.x - x) * dx + (b.y - y) * dy;
			if (!(p < 0 && q >= 0)) continue;
			double t = -p / (q - p);
			double u = a.x + ((double)b.x - a.x) * t - x;
			double v = a.y + ((double)b.y - a.y) * t - y;
			double time = a.time + (b.time - a.time) * t;
			if (radius > 0 && u*u + v*v <= radius*radius && time - since > TGMinCrossingGap) return time;
		}
		return -1;
	}
}

- (NSString *)splitMotionTrack:(double)time keep:(BOOL)keep
{
	NSMutableData *sealed;
	@synchronized (_sprites) {
		sealed = [self.motionTrack split:time keep:keep];
	}
	if (!sealed) return nil;
	uint32_t *header = sealed.mutableBytes;
	header[0] = TGTrackMagic;
	header[1] = TGTrackChecksum(sealed);
	return [sealed base64EncodedStringWithOptions:0];
}

- (BOOL)playMotionTrack:(TGSprite *)target offset:(int)offset encoded:(NSString *)encoded duration:(int)duration
{
	const NSUInteger maxBytes = 8 + TGTrackLimit * sizeof(TGRecordedPose);
	if (encoded.length > 4 * ((maxBytes + 2) / 3) || duration <= 0) return NO;
	NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
	if (data.length < 8 + 2 * sizeof(TGRecordedPose) || data.length > maxBytes
		|| (data.length - 8) % sizeof(TGRecordedPose)) return NO;
	const uint32_t *header = data.bytes;
	if (header[0] != TGTrackMagic || header[1] != TGTrackChecksum(data)) return NO;
	const TGRecordedPose *poses = (const TGRecordedPose *)(header + 2);
	int n = (int)((data.length - 8) / sizeof(*poses));
	for (int i = 0; i < n; i++) {
		TGRecordedPose p = poses[i];
		if (!(i ? p.time > poses[i-1].time : p.time == 0) || !isfinite(p.time) ||
			!isfinite(p.x) || !isfinite(p.y) || !isfinite(p.angle)) return NO;
	}
	if (fabs(poses[n-1].time - duration) > 1) return NO;
	@synchronized (_sprites) {
		TGMotionTrack *track = self.motionTrack;
		if (!track || !TGCanReplay(self, track->source, target)) return NO;
		[track hide];
		track->target = target;
		track->offset = offset;
		track->replay = data;
		track->cursor = 0;
		return YES;
	}
}

- (void)endMotionTrack
{
	@synchronized (_sprites) {
		[self.motionTrack hide];
		self.motionTrack = nil;
	}
}

- (BOOL)startMotionCapture:(TGSprite *)source capacity:(int)capacity
{
	if (!source || source.scene != self || capacity < 2 || capacity > TGTrackLimit) return NO;
	TGMotionCapture *take = [TGMotionCapture new];
	take->capacity = capacity;
	take->source = source;
	take->points = calloc(capacity, sizeof(TGMotionPoint));
	take->comparison = calloc(capacity, sizeof(TGMotionComparison));
	if (!take->points || !take->comparison) return NO;
	@synchronized (_sprites) {
		if (self.motion || self.motionTrack || source.scene != self) return NO;
		self.motion = take;
		return YES;
	}
}

- (BOOL)playMotionCapture:(TGSprite *)target zOffset:(int)offset
{
	@synchronized (_sprites) {
		TGMotionCapture *take = self.motion;
		if (!take || take->target || !take->count || take->count == take->capacity || take->overflow ||
			!TGCanReplay(self, take->source, target)) return NO;
		take->target = target;
		take->zOffset = offset;
		return YES;
	}
}

- (NSString *)endMotionCapture:(BOOL)exportTrace
{
	TGMotionCapture *take;
	@synchronized (_sprites) {
		take = self.motion;
		if (!take) return nil;
		self.motion = nil;
		if (take->target.scene == self) take->target.visible = NO;
	}
	return exportTrace && !take->overflow ? [take trace] : nil;
}

- (void)clear
{
	@synchronized (_sprites) {
		[self endMotionCapture:NO];
		[self.motionTrack hide];
		self.motionTrack = nil;
		for (TGSprite *s in _sprites) {
			[s markImpactGatesStale];
			s.scene = nil;
			s.attachTarget = nil;
			s.attachOpacity = 1.0f;
		}
		[_sprites removeAllObjects];
		_snapshotCache = nil;
		self.followTarget = nil;
	}
}

- (void)markZOrderDirty
{
	@synchronized (_sprites) {
		_zOrderDirty = YES;
		_snapshotCache = nil;
	}
}

- (void)addEmitter:(TGParticleEmitter *)emitter
{
	if (emitter == nil) {
		return;
	}
	@synchronized (_sprites) {
		if (![_emitters containsObject:emitter]) {
			[_emitters addObject:emitter];
		}
	}
}

- (void)removeEmitter:(TGParticleEmitter *)emitter
{
	if (emitter == nil) {
		return;
	}
	@synchronized (_sprites) {
		[_emitters removeObjectIdenticalTo:emitter];
	}
}

- (NSArray<TGParticleEmitter *> *)emittersSnapshot
{
	@synchronized (_sprites) {
		if (_emitters.count == 0) {
			return @[];
		}
		return [_emitters sortedArrayWithOptions:NSSortStable
								 usingComparator:^NSComparisonResult(TGParticleEmitter *a, TGParticleEmitter *b) {
			if (a.zIndex != b.zIndex) {
				return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
			}
			return NSOrderedSame;
		}];
	}
}

- (void)addRope:(TGRope *)rope
{
	if (rope == nil) {
		return;
	}
	@synchronized (_sprites) {
		if (![_ropes containsObject:rope]) {
			[_ropes addObject:rope];
		}
	}
}

- (void)removeRope:(TGRope *)rope
{
	if (rope == nil) {
		return;
	}
	@synchronized (_sprites) {
		[_ropes removeObjectIdenticalTo:rope];
	}
}

- (NSArray<TGRope *> *)ropesSnapshot
{
	@synchronized (_sprites) {
		if (_ropes.count == 0) {
			return @[];
		}
		return [_ropes sortedArrayWithOptions:NSSortStable
							  usingComparator:^NSComparisonResult(TGRope *a, TGRope *b) {
			if (a.zIndex != b.zIndex) {
				return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
			}
			return NSOrderedSame;
		}];
	}
}

- (void)addTileLayer:(TGTileLayer *)layer
{
	if (layer == nil) {
		return;
	}
	@synchronized (_sprites) {
		if (![_tileLayers containsObject:layer]) {
			[_tileLayers addObject:layer];
		}
	}
}

- (void)removeTileLayer:(TGTileLayer *)layer
{
	if (layer == nil) {
		return;
	}
	@synchronized (_sprites) {
		[_tileLayers removeObjectIdenticalTo:layer];
	}
}

- (NSArray<TGTileLayer *> *)tileLayersSnapshot
{
	@synchronized (_sprites) {
		return [self sortedLayersLocked];
	}
}

/** Caller holds the _sprites lock. */
- (NSArray<TGTileLayer *> *)sortedLayersLocked
{
	if (_tileLayers.count == 0) {
		return @[];
	}
	return [_tileLayers sortedArrayWithOptions:NSSortStable
							   usingComparator:^NSComparisonResult(TGTileLayer *a, TGTileLayer *b) {
		if (a.zIndex != b.zIndex) {
			return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
		}
		return NSOrderedSame;
	}];
}

- (NSArray<TGSprite *> *)snapshot
{
	@synchronized (_sprites) {
		// ySort scenes re-sort every frame (bottom edges move); everything
		// else reuses the copy until the list or z-order changes
		if (_snapshotCache != nil && !_zOrderDirty && !_hasYSort) {
			return _snapshotCache;
		}
		if (_zOrderDirty || _hasYSort) {
			// Stable sort — sprites with equal keys keep insertion order,
			// like Collections.sort on Android
			[_sprites sortWithOptions:NSSortStable
					  usingComparator:^NSComparisonResult(TGSprite *a, TGSprite *b) {
				if (a.zIndex != b.zIndex) {
					return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
				}
				if (a.ySort && b.ySort) {
					float ba = bottomEdge(a);
					float bb = bottomEdge(b);
					if (ba != bb) {
						return (ba < bb) ? NSOrderedAscending : NSOrderedDescending;
					}
				}
				return NSOrderedSame;
			}];
			_zOrderDirty = NO;
		}
		_snapshotCache = [_sprites copy];
		return _snapshotCache;
	}
}

- (NSArray<TGSprite *> *)prepareFrame:(float)dt
							 emitters:(NSArray<TGParticleEmitter *> **)emitters
								ropes:(NSArray<TGRope *> **)ropes
							   layers:(NSArray<TGTileLayer *> **)layers
{
	dt *= MAX(0.0f, self.timeScale);
	_physicsTime += dt;
	__block NSArray<TGSprite *> *list;
	__block NSArray<TGParticleEmitter *> *emitterList;
	__block NSArray<TGRope *> *ropeList;
	__block NSArray<TGTileLayer *> *layerList;
	__block BOOL hasYSort;

	// Capture all scene collections under the same lock. The renderer reuses
	// these exact arrays for update, collision and draw, so no second set of
	// snapshots is allocated later in the frame.
	@synchronized (_sprites) {
		if (_zOrderDirty) {
			[_sprites sortWithOptions:NSSortStable
					  usingComparator:^NSComparisonResult(TGSprite *a, TGSprite *b) {
				if (a.zIndex != b.zIndex) {
					return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
				}
				if (a.ySort && b.ySort) {
					float ba = bottomEdge(a);
					float bb = bottomEdge(b);
					if (ba != bb) {
						return (ba < bb) ? NSOrderedAscending : NSOrderedDescending;
					}
				}
				return NSOrderedSame;
			}];
			_zOrderDirty = NO;
		}
		list = [_sprites copy];
		emitterList = [_emitters sortedArrayWithOptions:NSSortStable
										 usingComparator:^NSComparisonResult(TGParticleEmitter *a, TGParticleEmitter *b) {
			if (a.zIndex != b.zIndex) {
				return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
			}
			return NSOrderedSame;
		}];
		ropeList = [_ropes sortedArrayWithOptions:NSSortStable
								  usingComparator:^NSComparisonResult(TGRope *a, TGRope *b) {
			if (a.zIndex != b.zIndex) {
				return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
			}
			return NSOrderedSame;
		}];
		layerList = [self sortedLayersLocked];
		hasYSort = _hasYSort;
	}

	for (TGSprite *s in list) {
		[s consumeImpactGatesStaleForScene:self];
		[s update:dt];
	}
	for (TGParticleEmitter *e in emitterList) {
		[e update:dt];
	}
	// Ropes after sprites, so a dragged/physics-moved head is current
	for (TGRope *rope in ropeList) {
		[rope update:dt];
	}
	[self.skidTrail update:dt];
	[self updateTimers:dt];
	[self wrapAndCollectTagged:list];
	[_broadphase rebuild:_tagged wrapWidth:[self worldWrapWidth]];
	[self resolveSolids:list layers:layerList];
	[self finishMotionAndAttachments:list];
	[self normalizeWrappedSprites:list];
	[self checkCollisions:list];
	if (dt > 0 && self.motionTrack) {
		@synchronized (_sprites) {
			TGMotionTrack *track = self.motionTrack;
			if (track && track->source.scene != self) {
				[track hide];
				self.motionTrack = nil;
			} else if (track) {
				if (track->target && track->target.scene != self) [track hide];
				if ([track step:dt]) {
					_zOrderDirty = YES;
					_snapshotCache = nil;
					hasYSort = YES;
				}
			}
		}
	}
	if (dt > 0 && self.motion) {
		@synchronized (_sprites) {
			TGMotionCapture *take = self.motion;
			if (take && (take->source.scene != self || (take->target && take->target.scene != self))) {
				[self endMotionCapture:NO];
			} else if ([take step:_physicsTime]) {
				_zOrderDirty = YES;
				_snapshotCache = nil;
				hasYSort = YES;
			}
		}
	}
	[self updateZoom:dt];
	[self updateFollow:dt];
	[self applyCameraBounds];
	[self updateShake:dt];

	// ySort depends on positions advanced above. Sort the frame-local array,
	// leaving the synchronized backing store untouched until a real z change.
	if (hasYSort) {
		list = [list sortedArrayWithOptions:NSSortStable
						 usingComparator:^NSComparisonResult(TGSprite *a, TGSprite *b) {
			if (a.zIndex != b.zIndex) {
				return (a.zIndex < b.zIndex) ? NSOrderedAscending : NSOrderedDescending;
			}
			if (a.ySort && b.ySort) {
				float ba = bottomEdge(a);
				float bb = bottomEdge(b);
				if (ba != bb) {
					return (ba < bb) ? NSOrderedAscending : NSOrderedDescending;
				}
			}
			return NSOrderedSame;
		}];
	}
	if (emitters != NULL) {
		*emitters = emitterList;
	}
	if (ropes != NULL) {
		*ropes = ropeList;
	}
	if (layers != NULL) {
		*layers = layerList;
	}
	return list;
}

- (void)update:(float)dt
{
	[self prepareFrame:dt emitters:NULL ropes:NULL layers:NULL];
}

- (void)shakeWithStrength:(float)strength duration:(float)duration
{
	_pendingShakeDuration = duration;
	_pendingShakeStrength = strength;
}

- (void)zoomToScale:(float)scale duration:(float)duration easing:(NSString *)easing
{
	@synchronized (self) {
		_zoomRequestEasing = easing;
	}
	_zoomRequestScale = scale;
	_zoomRequestDuration = duration;
	_zoomCancelRequested = NO;
	_zoomRequested = YES;
}

- (void)cancelZoom
{
	_zoomRequested = NO;
	_zoomCancelRequested = YES;
}

/**
 * zoomTo tween. The scale is interpolated geometrically, so a zoom from
 * 0.5x to 2x passes 1x at the halfway point instead of at a third of the
 * way — a linear ramp through scale factors looks like it rushes the near
 * end and crawls the far end. See the Android twin.
 */
- (void)updateZoom:(float)dt
{
	if (_zoomCancelRequested) {
		_zoomCancelRequested = NO;
		_zoomActive = NO;
	}
	if (_zoomRequested) {
		_zoomRequested = NO;
		_zoomFromScale = MAX(0.0001f, self.cameraScale);
		_zoomToScale = MAX(0.0001f, _zoomRequestScale);
		_zoomLength = _zoomRequestDuration;
		@synchronized (self) {
			_zoomCurve = _zoomRequestEasing;
		}
		_zoomElapsed = 0.0f;
		_zoomActive = YES;
	}
	if (!_zoomActive) {
		return;
	}
	_zoomElapsed += dt;
	if (_zoomLength <= 0.0f || _zoomElapsed >= _zoomLength) {
		self.cameraScale = _zoomToScale;
		_zoomActive = NO;
		id<TGSceneCameraListener> listener = self.cameraListener;
		if (listener != nil) {
			[listener onZoomComplete:_zoomToScale];
		}
		return;
	}
	float t = TGEasingApply(_zoomCurve, (float)(_zoomElapsed / _zoomLength));
	self.cameraScale = _zoomFromScale * powf(_zoomToScale / _zoomFromScale, t);
}

/** Eases the look-ahead lead toward the direction the target moves. */
- (void)updateLookAhead:(TGSprite *)target dt:(float)dt
{
	float aheadX = self.followLookAheadX;
	float aheadY = self.followLookAheadY;
	if (aheadX <= 0.0f && aheadY <= 0.0f) {
		_leadX = 0.0f;
		_leadY = 0.0f;
		return;
	}
	if (dt <= 0.0f) {
		return; // frozen clock: hold the lead where it is
	}
	static const float minSpeed = 10.0f; // px/s: below it the target stands still
	float wantX = 0.0f;
	float wantY = 0.0f;
	float vx = target.frameDeltaX / dt;
	float vy = target.frameDeltaY / dt;
	if (aheadX > 0.0f && fabsf(vx) > minSpeed) {
		wantX = vx > 0.0f ? aheadX : -aheadX;
	}
	if (aheadY > 0.0f && fabsf(vy) > minSpeed) {
		wantY = vy > 0.0f ? aheadY : -aheadY;
	}
	float smoothing = self.followLookAheadSmoothing;
	if (smoothing > 0.0f) {
		float factor = 1.0f - powf(1.0f - MIN(0.99f, smoothing), dt * 60.0f);
		_leadX += (wantX - _leadX) * factor;
		_leadY += (wantY - _leadY) * factor;
	} else {
		_leadX = wantX;
		_leadY = wantY;
	}
}

- (float)viewOriginX
{
	float s = MAX(0.0001f, self.cameraScale);
	return self.cameraX + (self.worldWidth - self.worldWidth / s) / 2.0f;
}

- (float)viewOriginY
{
	float s = MAX(0.0001f, self.cameraScale);
	return self.cameraY + (self.worldHeight - self.worldHeight / s) / 2.0f;
}

- (float)screenToWorldX:(float)sx
{
	return [self viewOriginX] + sx / MAX(0.0001f, self.cameraScale);
}

- (float)screenToWorldY:(float)sy
{
	return [self viewOriginY] + sy / MAX(0.0001f, self.cameraScale);
}

- (float)worldWrapWidth
{
	return self.worldWrapXEnabled ? self.worldWrapMaxX - self.worldWrapMinX : 0.0f;
}

- (float)normalizeWorldX:(float)x
{
	float width = [self worldWrapWidth];
	if (width <= 0.0f) {
		return x;
	}
	float normalized = fmodf(x - self.worldWrapMinX, width);
	if (normalized < 0.0f) {
		normalized += width;
	}
	return self.worldWrapMinX + normalized;
}

- (float)nearestWorldX:(float)x reference:(float)reference
{
	float width = [self worldWrapWidth];
	if (width <= 0.0f) {
		return x;
	}
	return x + floorf((reference - x) / width + 0.5f) * width;
}

- (float)worldToScreenX:(float)wx
{
	return (wx - [self viewOriginX]) * MAX(0.0001f, self.cameraScale);
}

- (float)worldToScreenY:(float)wy
{
	return (wy - [self viewOriginY]) * MAX(0.0001f, self.cameraScale);
}

/** Dead-zone follow, after physics so the camera never lags. */
- (void)updateFollow:(float)dt
{
	TGSprite *target = self.followTarget;
	float scale = MAX(0.0001f, self.cameraScale);
	float visibleH = self.worldHeight / scale;
	if (target == nil || visibleH <= 0.0f) {
		return;
	}
	if (target != _lastFollowTarget) {
		_lastFollowTarget = target;
		_leadX = 0.0f; // a new target starts centered, not with the old lead
		_leadY = 0.0f;
	}
	[self updateLookAhead:target dt:dt];
	// vertical dead-zone (fractions of the visible height)
	float top = visibleH * self.followTopFraction;
	float bottom = visibleH * self.followBottomFraction;
	float screenY = target.y + _leadY - [self viewOriginY];
	float desiredY = self.cameraY;
	if (screenY < top) {
		desiredY += screenY - top;
	} else if (screenY > bottom) {
		desiredY += screenY - bottom;
	}
	if (desiredY > self.cameraMaxY) {
		desiredY = self.cameraMaxY;
	}
	// horizontal dead-zone, only when enabled via follow options
	float desiredX = self.cameraX;
	if (self.followLeftFraction >= 0.0f) {
		float visibleW = self.worldWidth / scale;
		float left = visibleW * self.followLeftFraction;
		float right = visibleW * self.followRightFraction;
		float targetX = (self.worldWrapXEnabled && target.wrapWorldX && !target.screenFixed)
			? [self nearestWorldX:target.x reference:[self viewOriginX] + visibleW * 0.5f]
			: target.x;
		float screenX = targetX + _leadX - [self viewOriginX];
		if (screenX < left) {
			desiredX += screenX - left;
		} else if (screenX > right) {
			desiredX += screenX - right;
		}
	}
	float smoothing = self.followSmoothing;
	if (smoothing > 0.0f) {
		// time-corrected lerp: `smoothing` of the remaining distance per 1/60 s
		float factor = 1.0f - powf(1.0f - MIN(0.99f, smoothing), dt * 60.0f);
		self.cameraX += (desiredX - self.cameraX) * factor;
		self.cameraY += (desiredY - self.cameraY) * factor;
	} else {
		self.cameraX = desiredX;
		self.cameraY = desiredY;
	}
}

/** Keeps the visible rect inside the bounds rect (centers if smaller). */
- (void)applyCameraBounds
{
	if (!self.cameraBoundsEnabled) {
		return;
	}
	float scale = MAX(0.0001f, self.cameraScale);
	float visibleW = self.worldWidth / scale;
	float visibleH = self.worldHeight / scale;
	float originX = [self viewOriginX];
	float originY = [self viewOriginY];
	float maxOriginX = self.boundsMaxX - visibleW;
	float maxOriginY = self.boundsMaxY - visibleH;
	float clampedX = (maxOriginX < self.boundsMinX)
		? (self.boundsMinX + maxOriginX) / 2.0f
		: MIN(MAX(originX, self.boundsMinX), maxOriginX);
	float clampedY = (maxOriginY < self.boundsMinY)
		? (self.boundsMinY + maxOriginY) / 2.0f
		: MIN(MAX(originY, self.boundsMinY), maxOriginY);
	if (!self.worldWrapXEnabled) {
		self.cameraX += clampedX - originX;
	}
	self.cameraY += clampedY - originY;
}

/**
 * Camera shake: two fast, detuned sine waves scaled by a linear falloff.
 * The offset only shifts the projection (renderer), never cameraX/Y, so
 * follow, bounds and touch mapping stay unaffected.
 */
- (void)updateShake:(float)dt
{
	float pending = _pendingShakeStrength;
	if (pending >= 0.0f) {
		_pendingShakeStrength = -1.0f;
		_shakeStrength = pending;
		_shakeDuration = MAX(0.001f, _pendingShakeDuration);
		_shakeRemaining = _shakeDuration;
		_shakeTime = 0.0f;
	}
	if (_shakeRemaining <= 0.0f) {
		self.shakeOffsetX = 0.0f;
		self.shakeOffsetY = 0.0f;
		return;
	}
	_shakeRemaining -= dt;
	_shakeTime += dt;
	float falloff = MAX(0.0f, _shakeRemaining / _shakeDuration);
	self.shakeOffsetX = _shakeStrength * falloff * sinf(_shakeTime * 71.0f);
	self.shakeOffsetY = _shakeStrength * falloff * sinf(_shakeTime * 83.0f + 1.3f);
}

/** Collect collision candidates in scene order during the edge-wrap pass. */
- (void)wrapAndCollectTagged:(NSArray<TGSprite *> *)list
{
	[_tagged removeAllObjects];
	float w = self.worldWidth;
	float h = self.worldHeight;
	BOOL worldWrap = self.worldWrapXEnabled;
	BOOL wrap = worldWrap || (w > 0.0f && h > 0.0f);
	for (TGSprite *s in list) {
		// The broadphase reads positions only once wrapping is complete.
		if (s.collisionGroup != nil && s.visible) [_tagged addObject:s];
		if (!wrap) continue;
		if (worldWrap && s.wrapWorldX && !s.screenFixed) {
			s.x = [self normalizeWorldX:s.x];
			if (s.wrapAround && h > 0.0f) {
				float marginY = [s drawHeight] * fabsf(s.scaleY) / 2.0f;
				if (s.y < -marginY) {
					s.y = h + marginY;
				} else if (s.y > h + marginY) {
					s.y = -marginY;
				}
			}
			continue;
		}
		if (!s.wrapAround) {
			continue;
		}
		float marginX = [s drawWidth] * fabsf(s.scaleX) / 2.0f;
		float marginY = [s drawHeight] * fabsf(s.scaleY) / 2.0f;
		if (s.x < -marginX) {
			s.x = w + marginX;
		} else if (s.x > w + marginX) {
			s.x = -marginX;
		}
		if (s.y < -marginY) {
			s.y = h + marginY;
		} else if (s.y > h + marginY) {
			s.y = -marginY;
		}
	}
}

- (void)normalizeWrappedSprites:(NSArray<TGSprite *> *)list
{
	if (!self.worldWrapXEnabled) {
		return;
	}
	for (TGSprite *s in list) {
		if (s.wrapWorldX && !s.screenFixed) {
			s.x = [self normalizeWorldX:s.x];
		}
	}
}

- (BOOL)wraps:(TGSprite *)a with:(TGSprite *)b
{
	return self.worldWrapXEnabled && a.wrapWorldX && b.wrapWorldX
		&& !a.screenFixed && !b.screenFixed;
}

- (float)periodicOffsetFrom:(TGSprite *)reference to:(TGSprite *)other
{
	return [self wraps:reference with:other]
		? [self nearestWorldX:other.x reference:reference.x] - other.x : 0.0f;
}

- (void)shiftedHitCenter:(TGSprite *)sprite offsetX:(float)offsetX out:(float *)out
{
	[sprite hitCenter:out];
	out[0] += offsetX;
}

- (void)shiftedHitBox:(TGSprite *)sprite offsetX:(float)offsetX out:(float *)out
{
	[sprite hitBox:out];
	out[0] += offsetX;
}

- (void)shiftedAABB:(TGSprite *)sprite offsetX:(float)offsetX out:(float *)out
{
	[sprite computeAABB:out];
	out[0] += offsetX;
	out[2] += offsetX;
}

/**
 * Platformer collision resolution: sprites with `solidWith` groups are
 * pushed out of overlapping solids along the axis of least penetration.
 * Landing on top zeroes downward velocity, sets onGround and fires the
 * land callback on the ground-touch transition.
 */
/**
 * Swept AABB: does a point moving from (cx, cy) by (dx, dy) this frame
 * cross the box? Callers inflate the box by the mover's half extents
 * (Minkowski sum), turning box-vs-box sweeping into this segment test
 * (slab method). Catches fast movers that would tunnel straight through
 * thin targets between frames. Render thread only.
 */
/** Segment vs circle, same frame as the caller: smallest t in [0,1], or -1
 *  when it misses. Starting inside counts as t = 0. */
- (float)segmentFromX:(float)px y:(float)py dx:(float)dx dy:(float)dy
			vsCircleX:(float)cx y:(float)cy radius:(float)radius
{
	float fx = px - cx;
	float fy = py - cy;
	if (fx * fx + fy * fy <= radius * radius) {
		return 0.0f;
	}
	float a = dx * dx + dy * dy;
	float b = 2.0f * (fx * dx + fy * dy);
	float c = fx * fx + fy * fy - radius * radius;
	float disc = b * b - 4.0f * a * c;
	if (a < 1e-6f || disc < 0.0f) {
		return -1.0f;
	}
	float t = (-b - sqrtf(disc)) / (2.0f * a);
	return (t >= 0.0f && t <= 1.0f) ? t : -1.0f;
}

- (BOOL)sweptHitFromX:(float)cx y:(float)cy dx:(float)dx dy:(float)dy
				 minX:(float)minX minY:(float)minY maxX:(float)maxX maxY:(float)maxY
{
	return TGSegmentVsAabb(cx, cy, dx, dy, minX, minY, maxX, maxY, _sweptResult);
}

/** The slab test itself, writing {entry time, entry axis} into result —
 *  a plain function so raycast can run it from the main thread with its
 *  own buffer, never racing the render thread's _sweptResult. */
static BOOL TGSegmentVsAabb(float cx, float cy, float dx, float dy,
							float minX, float minY, float maxX, float maxY,
							float *result)
{
	float tmin = 0.0f;
	float tmax = 1.0f;
	float axis = 0.0f;
	if (dx > -1e-6f && dx < 1e-6f) {
		if (cx < minX || cx > maxX) {
			return NO;
		}
	} else {
		float t1 = (minX - cx) / dx;
		float t2 = (maxX - cx) / dx;
		if (t1 > t2) {
			float t = t1;
			t1 = t2;
			t2 = t;
		}
		if (t1 > tmin) {
			tmin = t1;
		}
		if (t2 < tmax) {
			tmax = t2;
		}
		if (tmin > tmax) {
			return NO;
		}
	}
	if (dy > -1e-6f && dy < 1e-6f) {
		if (cy < minY || cy > maxY) {
			return NO;
		}
	} else {
		float t1 = (minY - cy) / dy;
		float t2 = (maxY - cy) / dy;
		if (t1 > t2) {
			float t = t1;
			t1 = t2;
			t2 = t;
		}
		if (t1 > tmin) {
			tmin = t1;
			axis = 1.0f;
		}
		if (t2 < tmax) {
			tmax = t2;
		}
		if (tmin > tmax) {
			return NO;
		}
	}
	result[0] = tmin;
	result[1] = axis;
	return YES;
}

/** Whether a sprite takes part in a spatial query: visible, tagged, in
 *  world space, and in `groups` when a filter is given. */
static BOOL TGQueryable(TGSprite *s, NSSet<NSString *> *groups)
{
	NSString *group = s.collisionGroup;
	return group != nil && s.visible && !s.screenFixed
		&& (groups == nil || groups.count == 0 || [groups containsObject:group]);
}

static BOOL TGCircleTouchesRect(float cx, float cy, float r,
								float minX, float minY, float maxX, float maxY)
{
	float closestX = MIN(MAX(cx, minX), maxX);
	float closestY = MIN(MAX(cy, minY), maxY);
	float dx = cx - closestX;
	float dy = cy - closestY;
	return dx * dx + dy * dy < r * r;
}

/** Point inside a turned box: take the point into the box's frame. */
static BOOL TGPointInObb(float px, float py, const float *box)
{
	float c = cosf(box[4]);
	float s = sinf(box[4]);
	float rx = px - box[0];
	float ry = py - box[1];
	float lx = rx * c + ry * s;
	float ly = -rx * s + ry * c;
	return fabsf(lx) <= box[2] && fabsf(ly) <= box[3];
}

/**
 * Separating-axis test of an axis-aligned rect against a turned box.
 * Self-contained (unlike obbVsObb, which shares the render thread's
 * scratch) so a query thread can run it at any time.
 */
static BOOL TGRectTouchesObb(float minX, float minY, float maxX, float maxY, const float *box)
{
	float hw = (maxX - minX) / 2.0f;
	float hh = (maxY - minY) / 2.0f;
	float dx = box[0] - (minX + maxX) / 2.0f;
	float dy = box[1] - (minY + maxY) / 2.0f;
	float c = cosf(box[4]);
	float s = sinf(box[4]);
	float absCos = fabsf(c);
	float absSin = fabsf(s);
	// the world axes: how far the turned box reaches along x and y
	if (fabsf(dx) >= hw + box[2] * absCos + box[3] * absSin
			|| fabsf(dy) >= hh + box[2] * absSin + box[3] * absCos) {
		return NO;
	}
	// the box's own axes: how far the rect reaches along each
	float along = dx * c + dy * s;
	if (fabsf(along) >= box[2] + hw * absCos + hh * absSin) {
		return NO;
	}
	along = -dx * s + dy * c;
	return fabsf(along) < box[3] + hw * absSin + hh * absCos;
}

- (NSArray<TGSprite *> *)spritesInRectMinX:(float)minX minY:(float)minY
									  maxX:(float)maxX maxY:(float)maxY
									groups:(NSSet<NSString *> *)groups
{
	NSMutableArray<TGSprite *> *hits = [NSMutableArray array];
	float box[5];
	float center[2];
	for (TGSprite *s in [self snapshot]) {
		if (!TGQueryable(s, groups)) {
			continue;
		}
		BOOL inside;
		if (s.circleHitbox) {
			[s hitCenter:center];
			inside = TGCircleTouchesRect(center[0], center[1], [s hitRadius], minX, minY, maxX, maxY);
		} else if (s.obbHitbox) {
			[s hitBox:box];
			inside = TGRectTouchesObb(minX, minY, maxX, maxY, box);
		} else {
			[s computeAABB:box];
			inside = box[0] < maxX && box[2] > minX && box[1] < maxY && box[3] > minY;
		}
		if (inside) {
			[hits addObject:s];
		}
	}
	return hits;
}

- (NSArray<TGSprite *> *)spritesNearX:(float)x y:(float)y radius:(float)radius
							   groups:(NSSet<NSString *> *)groups
							distances:(NSMutableArray<NSNumber *> *)distances
{
	NSMutableArray<NSArray *> *rows = [NSMutableArray array]; // @[sprite, @(distance)]
	float box[5];
	float center[2];
	float contact[3];
	for (TGSprite *s in [self snapshot]) {
		if (!TGQueryable(s, groups)) {
			continue;
		}
		[s hitCenter:center];
		BOOL inside;
		if (s.circleHitbox) {
			float reach = radius + [s hitRadius];
			float dx = center[0] - x;
			float dy = center[1] - y;
			inside = dx * dx + dy * dy < reach * reach;
		} else if (s.obbHitbox) {
			[s hitBox:box];
			inside = [self circleAtX:x y:y radius:radius vsObb:box vx:0.0f vy:0.0f out:contact];
		} else {
			[s computeAABB:box];
			inside = TGCircleTouchesRect(x, y, radius, box[0], box[1], box[2], box[3]);
		}
		if (inside) {
			[rows addObject:@[s, @(hypotf(center[0] - x, center[1] - y))]];
		}
	}
	// the distance is captured per row, so the sort never reads a live property
	[rows sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
		return [(NSNumber *)a[1] compare:(NSNumber *)b[1]];
	}];
	NSMutableArray<TGSprite *> *hits = [NSMutableArray arrayWithCapacity:rows.count];
	for (NSArray *row in rows) {
		[hits addObject:row[0]];
		[distances addObject:row[1]];
	}
	return hits;
}

- (TGSprite *)spriteAtX:(float)x y:(float)y groups:(NSSet<NSString *> *)groups
{
	NSArray<TGSprite *> *list = [self snapshot];
	float box[5];
	float center[2];
	for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
		TGSprite *s = list[i];
		if (!TGQueryable(s, groups)) {
			continue;
		}
		if (s.circleHitbox) {
			[s hitCenter:center];
			float r = [s hitRadius];
			float dx = x - center[0];
			float dy = y - center[1];
			if (dx * dx + dy * dy <= r * r) {
				return s;
			}
		} else if (s.obbHitbox) {
			[s hitBox:box];
			if (TGPointInObb(x, y, box)) {
				return s;
			}
		} else {
			[s computeAABB:box];
			if (x >= box[0] && x <= box[2] && y >= box[1] && y <= box[3]) {
				return s;
			}
		}
	}
	return nil;
}

- (TGSprite *)raycastFromX:(float)x0 y:(float)y0 toX:(float)x1 y:(float)y1
					groups:(NSSet<NSString *> *)groups out:(float *)out
{
	float dx = x1 - x0;
	float dy = y1 - y0;
	float rayLength = hypotf(dx, dy);
	float box[4];
	float center[2];
	float entry[2];
	float bestT = FLT_MAX;
	TGSprite *best = nil;
	float bestNormalX = 0.0f;
	float bestNormalY = 0.0f;
	for (TGSprite *s in [self snapshot]) {
		NSString *group = s.collisionGroup;
		if (group == nil || !s.visible || s.screenFixed
				|| (groups != nil && groups.count > 0 && ![groups containsObject:group])) {
			continue;
		}
		if (s.circleHitbox) {
			// Ray vs circle: solve |P0 + t*d - C|^2 = r^2 for the
			// smallest t in [0, 1]
			[s hitCenter:center];
			float r = [s hitRadius];
			float fx = x0 - center[0];
			float fy = y0 - center[1];
			float t;
			if (fx * fx + fy * fy <= r * r) {
				t = 0.0f; // started inside
			} else {
				float a = dx * dx + dy * dy;
				float b = 2.0f * (fx * dx + fy * dy);
				float c = fx * fx + fy * fy - r * r;
				float disc = b * b - 4.0f * a * c;
				if (a < 1e-6f || disc < 0.0f) {
					continue;
				}
				t = (-b - sqrtf(disc)) / (2.0f * a);
				if (t < 0.0f || t > 1.0f) {
					continue;
				}
			}
			if (t < bestT) {
				bestT = t;
				best = s;
				float hx = x0 + dx * t;
				float hy = y0 + dy * t;
				float nl = hypotf(hx - center[0], hy - center[1]);
				bestNormalX = (nl > 1e-6f) ? (hx - center[0]) / nl : 0.0f;
				bestNormalY = (nl > 1e-6f) ? (hy - center[1]) / nl : 0.0f;
			}
		} else if (s.obbHitbox) {
			// Ray vs a turned rect: take the ray into the box's frame, run
			// the same slab test, rotate the normal back out
			float rayBox[5];
			[s hitBox:rayBox];
			float bc = cosf(rayBox[4]);
			float bs = sinf(rayBox[4]);
			float rx = x0 - rayBox[0];
			float ry = y0 - rayBox[1];
			float lx = rx * bc + ry * bs;
			float ly = -rx * bs + ry * bc;
			float ldx = dx * bc + dy * bs;
			float ldy = -dx * bs + dy * bc;
			if (!TGSegmentVsAabb(lx, ly, ldx, ldy,
					-rayBox[2], -rayBox[3], rayBox[2], rayBox[3], entry)) {
				continue;
			}
			if (entry[0] < bestT) {
				bestT = entry[0];
				best = s;
				float lnx, lny;
				if (entry[1] == 0.0f) {
					lnx = (ldx > 0.0f) ? -1.0f : (ldx < 0.0f) ? 1.0f : 0.0f;
					lny = 0.0f;
				} else {
					lnx = 0.0f;
					lny = (ldy > 0.0f) ? -1.0f : (ldy < 0.0f) ? 1.0f : 0.0f;
				}
				bestNormalX = lnx * bc - lny * bs;
				bestNormalY = lnx * bs + lny * bc;
			}
		} else {
			[s computeAABB:box];
			if (!TGSegmentVsAabb(x0, y0, dx, dy, box[0], box[1], box[2], box[3], entry)) {
				continue;
			}
			if (entry[0] < bestT) {
				bestT = entry[0];
				best = s;
				if (entry[1] == 0.0f) {
					bestNormalX = (dx > 0.0f) ? -1.0f : (dx < 0.0f) ? 1.0f : 0.0f;
					bestNormalY = 0.0f;
				} else {
					bestNormalX = 0.0f;
					bestNormalY = (dy > 0.0f) ? -1.0f : (dy < 0.0f) ? 1.0f : 0.0f;
				}
			}
		}
	}
	if (best == nil) {
		return nil;
	}
	out[0] = x0 + dx * bestT;
	out[1] = y0 + dy * bestT;
	out[2] = rayLength * bestT;
	out[3] = bestNormalX;
	out[4] = bestNormalY;
	return best;
}

- (NSArray<NSNumber *> *)findPathFromX:(float)startX y:(float)startY
								   toX:(float)goalX y:(float)goalY
								groups:(NSSet<NSString *> *)groups
							  cellSize:(float)cellSize clearance:(float)clearance
								  minX:(float)minX minY:(float)minY
								  maxX:(float)maxX maxY:(float)maxY
							 diagonals:(BOOL)diagonals simplify:(BOOL)simplify
{
	return [TGPathfinder findInSprites:[self snapshot] layers:[self tileLayersSnapshot] groups:groups
								startX:startX startY:startY goalX:goalX goalY:goalY
							  cellSize:cellSize clearance:clearance
								  minX:minX minY:minY maxX:maxX maxY:maxY
							 diagonals:diagonals simplify:simplify];
}

/**
 * Path-of-travel overlap test for swept sprites: did the mover's box
 * cross the target's box at any point this frame? Relative motion, so a
 * fast target can't slip past a slow bullet either.
 */
/** Circle centre segment against a box expanded by the circle radius. */
- (BOOL)sweptCircleBoxFromX:(float)x y:(float)y dx:(float)dx dy:(float)dy
				 halfWidth:(float)hw halfHeight:(float)hh radius:(float)radius
{
	// Two face strips and four corner disks form the rounded rectangle.
	if ([self sweptHitFromX:x y:y dx:dx dy:dy minX:-hw - radius minY:-hh maxX:hw + radius maxY:hh]
			|| [self sweptHitFromX:x y:y dx:dx dy:dy minX:-hw minY:-hh - radius maxX:hw maxY:hh + radius]) {
		return YES;
	}
	for (int i = 0; i < 4; i++) {
		float cx = ((i & 1) == 0) ? -hw : hw;
		float cy = (i < 2) ? -hh : hh;
		if ([self segmentFromX:x y:y dx:dx dy:dy vsCircleX:cx y:cy radius:radius] >= 0.0f) {
			return YES;
		}
	}
	return NO;
}

- (BOOL)sweptShapesOverlap:(TGSprite *)s with:(TGSprite *)other offsetX:(float)otherOffsetX
{
	float dx = s.frameDeltaX - other.frameDeltaX;
	float dy = s.frameDeltaY - other.frameDeltaY;
	if (dx * dx + dy * dy < 1e-4f) {
		return NO;
	}
	if (s.circleHitbox && other.circleHitbox) {
		[s hitCenter:_centerA];
		[self shiftedHitCenter:other offsetX:otherOffsetX out:_centerB];
		// Relative segment against the Minkowski circle, not its bounding box.
		float fx = _centerA[0] - _centerB[0] - dx;
		float fy = _centerA[1] - _centerB[1] - dy;
		float t = fmaxf(0.0f, fminf(1.0f, -(fx * dx + fy * dy) / (dx * dx + dy * dy)));
		float px = fx + t * dx;
		float py = fy + t * dy;
		float radius = [s hitRadius] + [other hitRadius];
		return px * px + py * py < radius * radius;
	}
	if (s.circleHitbox || other.circleHitbox) {
		TGSprite *circle = s.circleHitbox ? s : other;
		TGSprite *rect = s.circleHitbox ? other : s;
		[self shiftedHitCenter:circle offsetX:circle == other ? otherOffsetX : 0.0f out:_centerA];
		float rectOffsetX = rect == other ? otherOffsetX : 0.0f;
		if (rect.obbHitbox) {
			[self shiftedHitBox:rect offsetX:rectOffsetX out:_boxB];
		} else {
			[self shiftedAABB:rect offsetX:rectOffsetX out:_aabbB];
			_boxB[0] = (_aabbB[0] + _aabbB[2]) / 2.0f;
			_boxB[1] = (_aabbB[1] + _aabbB[3]) / 2.0f;
			_boxB[2] = (_aabbB[2] - _aabbB[0]) / 2.0f;
			_boxB[3] = (_aabbB[3] - _aabbB[1]) / 2.0f;
			_boxB[4] = 0.0f;
		}
		// Freeze the box at its end position and sweep the relative centre.
		float direction = circle == s ? 1.0f : -1.0f;
		dx *= direction;
		dy *= direction;
		float x = _centerA[0] - _boxB[0] - dx;
		float y = _centerA[1] - _boxB[1] - dy;
		float cos = cosf(_boxB[4]);
		float sin = sinf(_boxB[4]);
		return [self sweptCircleBoxFromX:x * cos + y * sin y:-x * sin + y * cos
			dx:dx * cos + dy * sin dy:-dx * sin + dy * cos
			halfWidth:_boxB[2] halfHeight:_boxB[3] radius:[circle hitRadius]];
	}
	[s computeAABB:_aabbA];
	[self shiftedAABB:other offsetX:otherOffsetX out:_aabbB];
	float hw = (_aabbA[2] - _aabbA[0]) / 2.0f;
	float hh = (_aabbA[3] - _aabbA[1]) / 2.0f;
	float cx = (_aabbA[0] + _aabbA[2]) / 2.0f - dx; // center at frame start
	float cy = (_aabbA[1] + _aabbA[3]) / 2.0f - dy;
	return [self sweptHitFromX:cx y:cy dx:dx dy:dy
						  minX:_aabbB[0] - hw minY:_aabbB[1] - hh
						  maxX:_aabbB[2] + hw maxY:_aabbB[3] + hh];
}

/**
 * Swept solid blocking: finds the earliest wall the sprite's movement
 * crossed this frame and pulls the sprite back to the impact point,
 * half a pixel past contact — the static resolver below then sees an
 * ordinary touch and handles push-out, restitution, onGround and the
 * land event exactly like a slow collision. Without this, a sprite
 * faster than a solid is thick teleports straight through it.
 *
 * Two circle hitboxes sweep as circles: the Minkowski sum of two circles
 * is a circle of radius r1 + r2, so the test is the same ray vs circle
 * the raycast API solves. Every other pairing — including a circle
 * against a rectangular solid — stays on the inflated-AABB Minkowski box.
 */
- (void)sweepAgainstSolids:(TGSprite *)s
					inList:(NSArray<TGSprite *> *)list
					layers:(NSArray<TGTileLayer *> *)layers
					groups:(NSSet<NSString *> *)groups
{
	float dx = s.frameDeltaX;
	float dy = s.frameDeltaY;
	float len2 = dx * dx + dy * dy;
	if (len2 < 1e-4f) {
		return;
	}
	BOOL circle = s.circleHitbox;
	float r = 0.0f;
	float cx, cy, hw = 0.0f, hh = 0.0f;
	if (circle) {
		[s hitCenter:_centerA];
		r = [s hitRadius];
		cx = _centerA[0] - dx; // center at frame start
		cy = _centerA[1] - dy;
	} else {
		[s computeAABB:_aabbA];
		hw = (_aabbA[2] - _aabbA[0]) / 2.0f;
		hh = (_aabbA[3] - _aabbA[1]) / 2.0f;
		cx = (_aabbA[0] + _aabbA[2]) / 2.0f - dx; // center at frame start
		cy = (_aabbA[1] + _aabbA[3]) / 2.0f - dy;
	}
	// Tile cells sweep on the inflated-AABB Minkowski box, circles too
	// (the same approximation a circle gets against a rect solid)
	float earliest = [self sweepAgainstTiles:s layers:layers groups:groups
										  cx:cx cy:cy dx:dx dy:dy
										  hw:circle ? r : hw hh:circle ? r : hh];
	float ex = circle ? r : hw;
	float ey = circle ? r : hh;
	NSArray<TGSprite *> *nearby = [_broadphase query:s
												minX:MIN(cx, cx + dx) - ex minY:MIN(cy, cy + dy) - ey
												maxX:MAX(cx, cx + dx) + ex maxY:MAX(cy, cy + dy) + ey];
	for (TGSprite *solid in nearby) {
		NSString *group = solid.collisionGroup;
		if (solid == s || group == nil || !solid.visible || ![groups containsObject:group]
				|| solid.solidMode != TGSolidBlock) {
			// contain would stop the ball against the OUTSIDE of the
			// boundary, and push bodies are meant to move — neither is a
			// wall, so neither belongs in a blocking sweep
			continue;
		}
		float solidOffsetX = [self periodicOffsetFrom:s to:solid];
		if (solid.obbHitbox) {
			// Take the whole sweep into the box's frame, where the box is
			// axis-aligned again and the existing Minkowski segment test
			// applies unchanged.
			[self shiftedHitBox:solid offsetX:solidOffsetX out:_boxB];
			float bc = cosf(_boxB[4]);
			float bs = sinf(_boxB[4]);
			float rx = cx - _boxB[0];
			float ry = cy - _boxB[1];
			float lx = rx * bc + ry * bs;
			float ly = -rx * bs + ry * bc;
			float ldx = dx * bc + dy * bs;
			float ldy = -dx * bs + dy * bc;
			float best = FLT_MAX;
			if (circle) {
				// The Minkowski sum of a circle and a rect is a ROUNDED rect:
				// the box grown on each axis, plus a quarter circle at each
				// corner. Growing it as a square instead pokes out by 1.41r
				// along the diagonal — which is exactly where a ball dropped
				// on a turned box's tip arrives. It gets stopped short of a
				// contact that then never happens, and hangs in mid-air for a
				// quarter second until it drifts off the phantom corner.
				if ([self sweptHitFromX:lx y:ly dx:ldx dy:ldy
									minX:-_boxB[2] - r minY:-_boxB[3]
									maxX:_boxB[2] + r maxY:_boxB[3]]) {
					best = _sweptResult[0];
				}
				if ([self sweptHitFromX:lx y:ly dx:ldx dy:ldy
									minX:-_boxB[2] minY:-_boxB[3] - r
									maxX:_boxB[2] maxY:_boxB[3] + r]
						&& _sweptResult[0] < best) {
					best = _sweptResult[0];
				}
				for (int i = 0; i < 4; i++) {
					float ccx = ((i & 1) == 0) ? -_boxB[2] : _boxB[2];
					float ccy = (i < 2) ? -_boxB[3] : _boxB[3];
					float t = [self segmentFromX:lx y:ly dx:ldx dy:ldy
									   vsCircleX:ccx y:ccy radius:r];
					if (t >= 0.0f && t < best) {
						best = t;
					}
				}
			} else if ([self sweptHitFromX:lx y:ly dx:ldx dy:ldy
									   minX:-_boxB[2] - hw minY:-_boxB[3] - hh
									   maxX:_boxB[2] + hw maxY:_boxB[3] + hh]) {
				best = _sweptResult[0];
			}
			if (best == FLT_MAX || best <= 0.0f) {
				// t = 0 means the sprite was already touching when the frame
				// began, and you cannot tunnel out of a contact you are
				// already in. Pulling it back for that is what pins a body
				// resting on a slope: it is dragged back to where it started
				// every frame while its speed along the surface keeps
				// climbing, until it finally breaks loose and looks like it
				// was launched. The static resolver owns this case.
				continue;
			}
			if (solid.oneWay && (dy <= 0.0f || s.velocityY < 0.0f)) {
				continue; // one-way: only a fall onto the upper face counts
			}
			if (best < earliest) {
				earliest = best;
			}
			continue;
		}
		if (circle && solid.circleHitbox) {
			[self shiftedHitCenter:solid offsetX:solidOffsetX out:_centerB];
			float sum = r + [solid hitRadius];
			float fx = cx - _centerB[0];
			float fy = cy - _centerB[1];
			float t;
			if (fx * fx + fy * fy <= sum * sum) {
				continue; // already touching: nothing to sweep, see above
			} else {
				float a = dx * dx + dy * dy;
				float b = 2.0f * (fx * dx + fy * dy);
				float c = fx * fx + fy * fy - sum * sum;
				float disc = b * b - 4.0f * a * c;
				if (disc < 0.0f) {
					continue;
				}
				t = (-b - sqrtf(disc)) / (2.0f * a);
				if (t < 0.0f || t > 1.0f) {
					continue;
				}
			}
			if (solid.oneWay) {
				// same top-face rule as the static resolver: the contact
				// normal has to point up out of the solid
				float hy = cy + dy * t - _centerB[1];
				float nl = hypotf(cx + dx * t - _centerB[0], hy);
				float ny = (nl > 1e-6f) ? hy / nl : -1.0f;
				if (ny > -0.7f || s.velocityY < 0.0f) {
					continue;
				}
			}
			if (t < earliest) {
				earliest = t;
			}
			continue;
		}
		[self shiftedAABB:solid offsetX:solidOffsetX out:_aabbB];
		if (![self sweptHitFromX:cx y:cy dx:dx dy:dy
							minX:_aabbB[0] - hw minY:_aabbB[1] - hh
							maxX:_aabbB[2] + hw maxY:_aabbB[3] + hh]) {
			continue;
		}
		float normalDelta = fabsf(_sweptResult[1] == 1.0f ? dy : dx);
		float normalStep = normalDelta * (1.0f - _sweptResult[0]);
		BOOL restingContact = _sweptResult[0] * normalDelta < 0.001f
			&& normalStep <= 0.5f
			&& cx + dx >= _aabbB[0] - hw && cx + dx <= _aabbB[2] + hw
			&& cy + dy >= _aabbB[1] - hh && cy + dy <= _aabbB[3] + hh;
		if (_sweptResult[0] <= 0.0f || restingContact) {
			// Float round-off can leave a resting body microunits outside
			// the face (t > 0). Let the static resolver slide that contact.
			// Only shallow normal motion belongs to the static resolver;
			// deep entry and full crossings still require the sweep.
			// Already overlapping when the frame began. There is nothing to
			// sweep out of a contact you are already in, and pulling the
			// sprite back for it drags a resting body backwards every frame
			// while its speed along the surface keeps building.
			continue;
		}
		if (solid.oneWay
				&& (_sweptResult[1] != 1.0f || dy <= 0.0f || s.velocityY < 0.0f)) {
			continue; // one-way: only falling onto the top face counts
		}
		if (_sweptResult[0] < earliest) {
			earliest = _sweptResult[0];
		}
	}
	if (earliest >= 1.0f) {
		return; // no crossing (end-position overlaps resolve statically)
	}
	float t = MIN(1.0f, earliest + 0.5f / sqrtf(len2));
	float back = 1.0f - t;
	s.x -= dx * back;
	s.y -= dy * back;
	// keep the carry delta honest in case something rides this sprite
	s.frameDeltaX -= dx * back;
	s.frameDeltaY -= dy * back;
}

// Populate the shared contact normal and penetration for either resolver.
- (BOOL)boxContact:(TGSprite *)a with:(TGSprite *)b offsetX:(float)bOffsetX
{
	[a hitBox:_boxA];
	[self shiftedHitBox:b offsetX:bOffsetX out:_boxB];
	return [self obb:_boxA vsObb:_boxB out:_contact];
}

// Contact for a pair with at least one oriented box. The solver expects
// a normal from b to a, while the circle test always points out of the box.
- (BOOL)orientedContact:(TGSprite *)a with:(TGSprite *)b offsetX:(float)bOffsetX
{
	if (!a.circleHitbox && !b.circleHitbox) {
		return [self boxContact:a with:b offsetX:bOffsetX];
	}
	TGSprite *circle = a.circleHitbox ? a : b;
	TGSprite *box = a.circleHitbox ? b : a;
	[self shiftedHitCenter:circle offsetX:(circle == b ? bOffsetX : 0.0f) out:_centerA];
	[self shiftedHitBox:box offsetX:(box == b ? bOffsetX : 0.0f) out:_boxB];
	if (![self circleAtX:_centerA[0] y:_centerA[1] radius:[circle hitRadius] vsObb:_boxB
					   vx:circle.velocityX - box.velocityX vy:circle.velocityY - box.velocityY out:_contact]) {
		return NO;
	}
	if (circle == b) {
		_contact[0] = -_contact[0];
		_contact[1] = -_contact[1];
	}
	return YES;
}

/** Shape-aware overlap test (rect/rect, circle/circle, circle/rect, and
 *  either of those against a rect that turns with its sprite). */
- (BOOL)shapesOverlap:(TGSprite *)a with:(TGSprite *)b offsetX:(float)bOffsetX
{
	if (a.obbHitbox || b.obbHitbox) {
		return [self orientedContact:a with:b offsetX:bOffsetX];
	}
	if (a.circleHitbox && b.circleHitbox) {
		[a hitCenter:_centerA];
		[self shiftedHitCenter:b offsetX:bOffsetX out:_centerB];
		float dx = _centerB[0] - _centerA[0];
		float dy = _centerB[1] - _centerA[1];
		float r = [a hitRadius] + [b hitRadius];
		return dx * dx + dy * dy < r * r;
	}
	if (a.circleHitbox || b.circleHitbox) {
		TGSprite *circle = a.circleHitbox ? a : b;
		TGSprite *rect = a.circleHitbox ? b : a;
		[self shiftedHitCenter:circle offsetX:(circle == b ? bOffsetX : 0.0f) out:_centerA];
		[self shiftedAABB:rect offsetX:(rect == b ? bOffsetX : 0.0f) out:_aabbB];
		float closestX = MIN(MAX(_centerA[0], _aabbB[0]), _aabbB[2]);
		float closestY = MIN(MAX(_centerA[1], _aabbB[1]), _aabbB[3]);
		float dx = _centerA[0] - closestX;
		float dy = _centerA[1] - closestY;
		float r = [circle hitRadius];
		return dx * dx + dy * dy < r * r;
	}
	[a computeAABB:_aabbA];
	[self shiftedAABB:b offsetX:bOffsetX out:_aabbB];
	return _aabbA[0] < _aabbB[2] && _aabbA[2] > _aabbB[0]
		&& _aabbA[1] < _aabbB[3] && _aabbA[3] > _aabbB[1];
}

/**
 * Moving platforms carry: before resolving, the rider inherits the
 * per-frame movement of the solid it stood on last frame, so it is
 * carried sideways and stays glued on the way down instead of
 * re-landing every frame. frameDelta excludes wrap teleports, and
 * direct JS position writes never enter it, so a teleporting
 * platform leaves its rider behind (as it should).
 */
- (void)carryByGround:(TGSprite *)s
{
	TGSprite *ground = s.groundSprite;
	if (ground == nil || s.dragged) { // a held finger outranks the platform
		return;
	}
	if (!ground.visible || ground.scene != self) {
		s.groundSprite = nil; // platform vanished under the rider
		return;
	}
	if (!ground.carryRiders) {
		return; // world-scroll terrain: the rider stays put
	}
	s.x += ground.frameDeltaX;
	s.y += ground.frameDeltaY;
}

/**
 * Circle against an oriented rect. The circle's center is taken into the
 * box's own frame, where the box is axis-aligned and the existing
 * closest-point test applies unchanged; the contact normal is rotated back
 * out at the end. out = { nx, ny, penetration }, normal pointing from the
 * box toward the circle. NO when they miss. See the Android twin.
 */
- (BOOL)circleAtX:(float)cx y:(float)cy radius:(float)r vsObb:(float *)box
			   vx:(float)vx vy:(float)vy out:(float *)out
{
	float cos_ = cosf(box[4]);
	float sin_ = sinf(box[4]);
	float rx = cx - box[0];
	float ry = cy - box[1];
	float lx = rx * cos_ + ry * sin_;   // into the box's frame
	float ly = -rx * sin_ + ry * cos_;
	float hx = box[2];
	float hy = box[3];
	float clampedX = MIN(MAX(lx, -hx), hx);
	float clampedY = MIN(MAX(ly, -hy), hy);
	float dx = lx - clampedX;
	float dy = ly - clampedY;
	float d2 = dx * dx + dy * dy;
	if (d2 >= r * r) {
		return NO;
	}
	// A corner is a point, and a point cannot hold anything up. Left with the
	// corner-to-center normal, a ball landing on the tip of a turned box takes
	// the hit almost straight up: at high restitution it pops into the air and
	// hangs there, at low restitution the bounce falls under the settle
	// threshold and the ball perches on the point and creeps off. Both read as
	// the ball freezing. Resolving against the face it is actually running
	// into makes it glance off in a third of a second instead.
	if (fabsf(fabsf(clampedX) - hx) < 1e-4f && fabsf(fabsf(clampedY) - hy) < 1e-4f) {
		float lvx = vx * cos_ + vy * sin_;
		float lvy = -vx * sin_ + vy * cos_;
		float faceX = (clampedX < 0.0f) ? -1.0f : (clampedX > 0.0f) ? 1.0f : 0.0f;
		float faceY = (clampedY < 0.0f) ? -1.0f : (clampedY > 0.0f) ? 1.0f : 0.0f;
		BOOL useX = (lvx * faceX) < (lvy * faceY); // the one it runs into
		float fnx = useX ? faceX : 0.0f;
		float fny = useX ? 0.0f : faceY;
		float gap = (lx * fnx + ly * fny) - (useX ? hx : hy);
		float pen = r - gap;
		if (pen > 0.0f) {
			out[0] = fnx * cos_ - fny * sin_;
			out[1] = fnx * sin_ + fny * cos_;
			out[2] = pen;
			return YES;
		}
	}
	float lnx, lny, penetration;
	if (d2 > 1e-6f) {
		float d = sqrtf(d2);
		lnx = dx / d;
		lny = dy / d;
		penetration = r - d;
	} else {
		// center inside the box — out through the nearest face
		float toLeft = lx + hx;
		float toRight = hx - lx;
		float toTop = ly + hy;
		float toBottom = hy - ly;
		float minFace = MIN(MIN(toLeft, toRight), MIN(toTop, toBottom));
		lnx = (minFace == toLeft) ? -1.0f : (minFace == toRight) ? 1.0f : 0.0f;
		lny = (lnx != 0.0f) ? 0.0f : (minFace == toTop) ? -1.0f : 1.0f;
		penetration = minFace + r;
	}
	out[0] = lnx * cos_ - lny * sin_;   // back into world space
	out[1] = lnx * sin_ + lny * cos_;
	out[2] = penetration;
	return YES;
}

/**
 * Two oriented rects, by separating axes. Rectangles only need four
 * candidate axes — each box's own two — and if the boxes overlap on all
 * four, the smallest of those overlaps is the shortest way out. An
 * unrotated box is just an oriented one at zero radians, so this also
 * covers a plain rect against a tilted platform. out = { nx, ny,
 * penetration }, normal pointing from b toward a. NO when any axis
 * separates them.
 */
- (BOOL)obb:(float *)a vsObb:(float *)b out:(float *)out
{
	float ca = cosf(a[4]);
	float sa = sinf(a[4]);
	float cb = cosf(b[4]);
	float sb = sinf(b[4]);
	_satAxes[0] = ca;   _satAxes[1] = sa;    // a's own two axes
	_satAxes[2] = -sa;  _satAxes[3] = ca;
	_satAxes[4] = cb;   _satAxes[5] = sb;    // b's
	_satAxes[6] = -sb;  _satAxes[7] = cb;
	float dx = a[0] - b[0];
	float dy = a[1] - b[1];
	float best = FLT_MAX;
	float bestX = 0.0f;
	float bestY = 0.0f;
	for (int i = 0; i < 4; i++) {
		float nx = _satAxes[i * 2];
		float ny = _satAxes[i * 2 + 1];
		// how far each box reaches along this axis from its own center
		float ra = a[2] * fabsf(nx * ca + ny * sa) + a[3] * fabsf(-nx * sa + ny * ca);
		float rb = b[2] * fabsf(nx * cb + ny * sb) + b[3] * fabsf(-nx * sb + ny * cb);
		float along = dx * nx + dy * ny;
		float overlap = ra + rb - fabsf(along);
		if (overlap <= 0.0f) {
			return NO; // a separating axis: they cannot be touching
		}
		if (overlap < best) {
			best = overlap;
			float sign = (along < 0.0f) ? -1.0f : 1.0f; // orient from b toward a
			bestX = nx * sign;
			bestY = ny * sign;
		}
	}
	out[0] = bestX;
	out[1] = bestY;
	out[2] = best;
	return YES;
}

/** Prepares one unilateral solid response for both possible receivers. */
- (void)dispatchSolidImpactFor:(TGSprite *)mover
						 solid:(TGSprite *)solid
					normalX:(float)normalX
					normalY:(float)normalY
				 restitution:(float)restitution
{
	if (!mover.solidImpactListening && !solid.solidImpactListening) {
		return;
	}
	float relativeVelocityX = mover.velocityX - solid.velocityX;
	float relativeVelocityY = mover.velocityY - solid.velocityY;
	float relativeAccelX = mover.frameAccelX - solid.frameAccelX;
	float relativeAccelY = mover.frameAccelY - solid.frameAccelY;
	float vn = relativeVelocityX * normalX + relativeVelocityY * normalY;
	float speed = 0.0f;
	if (vn < 0.0f) {
		float vnImpact = vn
			- (relativeAccelX * normalX + relativeAccelY * normalY);
		speed = MAX(0.0f, -vnImpact);
	}
	BOOL fireMover = [mover shouldEmitSolidImpactWith:solid
										 speed:speed
									physicsTime:_physicsTime
										 scene:self];
	BOOL fireSolid = [solid shouldEmitSolidImpactWith:mover
										 speed:speed
									physicsTime:_physicsTime
										 scene:self];
	if (!fireMover && !fireSolid) {
		return;
	}
	if (mover.circleHitbox) {
		[mover hitCenter:_centerA];
		_impactPoint[0] = _centerA[0] - normalX * [mover hitRadius];
		_impactPoint[1] = _centerA[1] - normalY * [mover hitRadius];
	} else {
		[self supportPointFor:mover directionX:-normalX directionY:-normalY out:_impactPoint];
	}
	[self fireSolidImpactFor:mover other:solid normalX:normalX normalY:normalY
						 speed:speed restitution:restitution enabled:fireMover];
	[self fireSolidImpactFor:solid other:mover normalX:-normalX normalY:-normalY
						 speed:speed restitution:restitution enabled:fireSolid];
}

/** Push pairs use relative velocity and relative native acceleration. */
- (void)dispatchBilateralSolidImpactFor:(TGSprite *)a
								 with:(TGSprite *)b
							normalX:(float)normalX
							normalY:(float)normalY
						 restitution:(float)restitution
{
	if (!a.solidImpactListening && !b.solidImpactListening) {
		return;
	}
	float relativeVelocityX = a.velocityX - b.velocityX;
	float relativeVelocityY = a.velocityY - b.velocityY;
	float relativeAccelX = a.frameAccelX - b.frameAccelX;
	float relativeAccelY = a.frameAccelY - b.frameAccelY;
	float vn = relativeVelocityX * normalX + relativeVelocityY * normalY;
	float speed = 0.0f;
	if (vn < 0.0f) {
		float vnImpact = vn
			- (relativeAccelX * normalX + relativeAccelY * normalY);
		speed = MAX(0.0f, -vnImpact);
	}
	BOOL fireA = [a shouldEmitSolidImpactWith:b speed:speed
		physicsTime:_physicsTime scene:self];
	BOOL fireB = [b shouldEmitSolidImpactWith:a speed:speed
		physicsTime:_physicsTime scene:self];
	if (!fireA && !fireB) {
		return;
	}
	if (a.circleHitbox || b.circleHitbox) {
		TGSprite *circle = a.circleHitbox ? a : b;
		[circle hitCenter:_centerA];
		// The normal points from b to a.
		float offset = circle == a ? -[circle hitRadius] : [circle hitRadius];
		_impactPoint[0] = _centerA[0] + normalX * offset;
		_impactPoint[1] = _centerA[1] + normalY * offset;
	} else {
		[self supportPointFor:a directionX:-normalX directionY:-normalY out:_impactPoint];
	}
	[self fireSolidImpactFor:a other:b normalX:normalX normalY:normalY
		 speed:speed restitution:restitution enabled:fireA];
	[self fireSolidImpactFor:b other:a normalX:-normalX normalY:-normalY
		 speed:speed restitution:restitution enabled:fireB];
}

- (void)fireSolidImpactFor:(TGSprite *)receiver
					 other:(TGSprite *)other
				normalX:(float)normalX
				normalY:(float)normalY
				   speed:(float)speed
			 restitution:(float)restitution
				 enabled:(BOOL)enabled
{
	if (!enabled) {
		return;
	}
	id<TGSpriteEventListener> listener = receiver.eventListener;
	if (listener != nil) {
		[listener sprite:receiver solidImpactWith:other
			contactX:_impactPoint[0] contactY:_impactPoint[1]
			normalX:normalX normalY:normalY speed:speed restitution:restitution];
	}
}

/** Face normals land on the face midpoint. OBB corner contacts are an
 *  approximation because this lightweight resolver has no manifold. */
- (void)supportPointFor:(TGSprite *)sprite
				 directionX:(float)directionX
				 directionY:(float)directionY
						 out:(float *)out
{
	const float epsilon = 1e-4f;
	if (sprite.obbHitbox) {
		[sprite hitBox:_impactBox];
		float c = cosf(_impactBox[4]);
		float s = sinf(_impactBox[4]);
		float axisXX = c;
		float axisXY = s;
		float axisYX = -s;
		float axisYY = c;
		float alongX = directionX * axisXX + directionY * axisXY;
		float alongY = directionX * axisYX + directionY * axisYY;
		out[0] = _impactBox[0];
		out[1] = _impactBox[1];
		if (fabsf(alongX) > epsilon) {
			float sign = (alongX < 0.0f) ? -1.0f : 1.0f;
			out[0] += axisXX * _impactBox[2] * sign;
			out[1] += axisXY * _impactBox[2] * sign;
		}
		if (fabsf(alongY) > epsilon) {
			float sign = (alongY < 0.0f) ? -1.0f : 1.0f;
			out[0] += axisYX * _impactBox[3] * sign;
			out[1] += axisYY * _impactBox[3] * sign;
		}
		return;
	}
	[sprite computeAABB:_impactAabb];
	out[0] = (_impactAabb[0] + _impactAabb[2]) * 0.5f;
	out[1] = (_impactAabb[1] + _impactAabb[3]) * 0.5f;
	if (directionX < -epsilon) {
		out[0] = _impactAabb[0];
	} else if (directionX > epsilon) {
		out[0] = _impactAabb[2];
	}
	if (directionY < -epsilon) {
		out[1] = _impactAabb[1];
	} else if (directionY > epsilon) {
		out[1] = _impactAabb[3];
	}
}

/**
 * Bilateral circle or oriented box solids: a pair that lists each other's groups and whose
 * sprites are both in `solidMode: 'push'` is resolved once, not once per
 * direction. Separation and the closing part of the relative velocity are
 * shared by inverse mass — for two equal circles with restitution 1 that is
 * a straight swap of the normal components, which is what a break shot
 * needs; a heavy body barely notices a light one. Tangential velocity is
 * untouched: no friction, no spin. See the Android twin.
 *
 * Runs before the one-sided resolver, which skips push solids, so a pair is
 * never corrected twice in a frame.
 */
- (void)resolveBilateralPairs:(NSArray<TGSprite *> *)list
{
	// A pair needs a collisionGroup on both sides: the tagged list suffices.
	// Each pair is handled once, from the side with the lower index.
	NSUInteger n = _tagged.count;
	for (NSUInteger i = 0; i < n; i++) {
		TGSprite *a = _tagged[i];
		NSSet<NSString *> *ga = a.solidWith;
		if ((!a.circleHitbox && !a.obbHitbox) || !a.visible || ga.count == 0
				|| a.solidMode != TGSolidPush) {
			continue;
		}
		NSArray<TGSprite *> *nearby = [_broadphase queryShape:a];
		for (TGSprite *b in nearby) {
			if (b.taggedIndex <= (NSInteger)i || ![self isBilateralPair:a with:b groups:ga]) {
				continue;
			}
			float nx, ny, penetration;
			if (a.obbHitbox || b.obbHitbox) {
				if (![self orientedContact:a with:b offsetX:[self periodicOffsetFrom:a to:b]]) {
					continue;
				}
				nx = _contact[0];
				ny = _contact[1];
				penetration = _contact[2];
			} else {
				[a hitCenter:_centerA];
				[self shiftedHitCenter:b offsetX:[self periodicOffsetFrom:a to:b] out:_centerB];
				float dx = _centerA[0] - _centerB[0];
				float dy = _centerA[1] - _centerB[1];
				float sum = [a hitRadius] + [b hitRadius];
				float d2 = dx * dx + dy * dy;
				if (d2 >= sum * sum) {
					continue;
				}
				if (d2 > 1e-6f) {
					float d = sqrtf(d2);
					nx = dx / d;
					ny = dy / d;
					penetration = sum - d;
				} else {
					// concentric — the geometry carries no direction
					nx = 0.0f;
					ny = -1.0f;
					penetration = sum;
				}
			}
			// Share the separation by inverse mass instead of moving one
			// body all of it: the lighter body gives way
			float invMassA = 1.0f / MAX(TGMinMass, a.mass);
			float invMassB = 1.0f / MAX(TGMinMass, b.mass);
			float invMassSum = invMassA + invMassB;
			if (penetration > TGSlop) {
				float shareA = penetration * invMassA / invMassSum;
				float shareB = penetration - shareA;
				a.x += nx * shareA;
				a.y += ny * shareA;
				b.x -= nx * shareB;
				b.y -= ny * shareB;
			}
			float e = MAX(a.restitution, b.restitution);
			[self dispatchBilateralSolidImpactFor:a with:b normalX:nx normalY:ny
				restitution:e];
			float vn = (a.velocityX - b.velocityX) * nx
					 + (a.velocityY - b.velocityY) * ny;
			if (vn >= 0.0f) {
				continue; // already separating — leave the velocities alone
			}
			// One impulse along the normal, split by inverse mass: at equal
			// masses each body takes half of (1 + e) * vn, in opposite
			// directions. The springier of the two wins — the same mix a body
			// gets against a static surface.
			float impulse = -(1.0f + e) * vn / invMassSum;
			a.velocityX += impulse * invMassA * nx;
			a.velocityY += impulse * invMassA * ny;
			b.velocityX -= impulse * invMassB * nx;
			b.velocityY -= impulse * invMassB * ny;
		}
	}
}

/** Circles and oriented boxes in any combination, both visible, both in push mode, and each listing the
 *  other's group. Anything less falls through to the ordinary one-sided
 *  resolver, so `solidWith` keeps its old meaning by default — including a
 *  one-way pairing, where only one side names the other. */
- (BOOL)isBilateralPair:(TGSprite *)a with:(TGSprite *)b groups:(NSSet<NSString *> *)ga
{
	if (!a.visible || a.solidMode != TGSolidPush) {
		return NO;
	}
	if (!b.visible || b.solidMode != TGSolidPush) {
		return NO;
	}
	NSSet<NSString *> *gb = b.solidWith;
	return (a.circleHitbox || a.obbHitbox) && (b.circleHitbox || b.obbHitbox)
		&& a.collisionGroup != nil && b.collisionGroup != nil
		&& [ga containsObject:b.collisionGroup]
		&& [gb containsObject:a.collisionGroup];
}

- (void)resolveSolids:(NSArray<TGSprite *> *)list layers:(NSArray<TGTileLayer *> *)layers
{
	[self resolveBilateralPairs:list];
	for (TGSprite *s in list) {
		NSSet<NSString *> *groups = s.solidWith;
		if (groups.count == 0 || !s.visible) {
			continue;
		}
		[self carryByGround:s];
		if (s.swept) {
			[self sweepAgainstSolids:s inList:list layers:layers groups:groups];
		}
		if (s.circleHitbox) {
			[self resolveCircleSolids:s inList:list layers:layers groups:groups];
			continue;
		}
		BOOL wasOnGround = s.onGround;
		BOOL grounded = NO;
		TGSprite *groundedOn = nil;
		NSInteger wasWall = s.wallSide;
		NSInteger wall = 0;
		TGSprite *wallOn = nil;
		// The level comes first, moving solids on top of it
		NSInteger tiles = [self resolveTileRect:s layers:layers groups:groups];
		[s computeAABB:_aabbA];
		NSArray<TGSprite *> *nearby = [_broadphase query:s minX:_aabbA[0] minY:_aabbA[1]
													maxX:_aabbA[2] maxY:_aabbA[3]];
		for (TGSprite *solid in nearby) {
			NSString *group = solid.collisionGroup;
			if (solid == s || group == nil || !solid.visible || ![groups containsObject:group]) {
				continue;
			}
			if (s.obbHitbox && [self isBilateralPair:s with:solid groups:groups]) {
				continue; // already resolved once as a pair
			}
			// Bounciness belongs to the contact, not to one side of it: the
			// springier of the two surfaces wins, the way Box2D mixes it.
			// Every solid defaults to 0, so a scene that never sets it on a
			// surface behaves exactly as before — but a floor can now be
			// given a bounce of its own without making the ball bouncy
			// everywhere else it touches.
			float e = MAX(s.restitution, solid.restitution);
			float solidOffsetX = [self periodicOffsetFrom:s to:solid];
			if (solid.obbHitbox || s.obbHitbox) {
				// Separating axes instead of the two screen axes, so a
				// tilted platform pushes along its own face — which is what
				// lets a rider slide down a slope instead of standing on an
				// invisible ledge.
				if (![self boxContact:s with:solid offsetX:solidOffsetX]) {
					continue;
				}
				float nx = _contact[0];
				float ny = _contact[1];
				float penetration = _contact[2];
				if (solid.oneWay && (ny > -0.7f || s.velocityY < 0.0f)) {
					continue; // one-way: riders only catch on the upper face
				}
				if (penetration > TGSlop) {
					s.x += nx * penetration;
					s.y += ny * penetration;
				}
				if (TGWallFromNormal(nx) != 0) {
					wall = TGWallFromNormal(nx);
					wallOn = solid;
				}
				[self dispatchSolidImpactFor:s solid:solid normalX:nx normalY:ny
					restitution:e];
				float vn = s.velocityX * nx + s.velocityY * ny;
				if (vn < 0.0f) {
					float bounce = -vn * e;
					if (e > 0.0f && bounce > 40.0f) {
						s.velocityX -= (1.0f + e) * vn * nx;
						s.velocityY -= (1.0f + e) * vn * ny;
					} else {
						s.velocityX -= vn * nx;
						s.velocityY -= vn * ny;
						if (ny < -0.7f) {
							grounded = YES;
							groundedOn = solid;
						}
					}
				}
				[s computeAABB:_aabbA]; // position changed — refresh for the next solid
				continue;
			}
			[self shiftedAABB:solid offsetX:solidOffsetX out:_aabbB];
			float overlapX = MIN(_aabbA[2], _aabbB[2]) - MAX(_aabbA[0], _aabbB[0]);
			float overlapY = MIN(_aabbA[3], _aabbB[3]) - MAX(_aabbA[1], _aabbB[1]);
			if (overlapX <= 0.0f || overlapY <= 0.0f) {
				continue;
			}
			BOOL fromAbove = _aabbA[1] + _aabbA[3] < _aabbB[1] + _aabbB[3];
			if (solid.oneWay) {
				// pass-through except when falling onto the top edge:
				// the rider's bottom was above it last frame
				if (s.velocityY < 0.0f || _aabbA[3] - s.frameDeltaY > _aabbB[1] + 2.0f) {
					continue;
				}
				fromAbove = YES; // one-way only ever resolves as a landing
			}
			if (overlapY <= overlapX || solid.oneWay) {
				// vertical resolution (compare AABB centers, *2 avoids the division)
				if (fromAbove) {
					float normalX = 0.0f;
					float normalY = -1.0f;
					s.y -= overlapY; // hit the solid from above
					[self dispatchSolidImpactFor:s solid:solid normalX:normalX normalY:normalY
						restitution:e];
					float bounce = (e > 0.0f && s.velocityY > 0.0f)
						? s.velocityY * e : 0.0f;
					if (bounce > 40.0f) {
						s.velocityY = -bounce; // rigid-body bounce
					} else {
						if (s.velocityY > 0.0f) {
							s.velocityY = 0.0f;
						}
						grounded = YES;
						groundedOn = solid;
					}
				} else {
					float normalX = 0.0f;
					float normalY = 1.0f;
					s.y += overlapY; // bumped from below
					[self dispatchSolidImpactFor:s solid:solid normalX:normalX normalY:normalY
						restitution:e];
					if (s.velocityY < 0.0f) {
						s.velocityY = (e > 0.0f) ? -s.velocityY * e : 0.0f;
					}
				}
			} else {
				// horizontal resolution (walls); bouncy sprites reflect,
				// others keep velocity so held-button movement resumes
				// as soon as the wall ends
				if (_aabbA[0] + _aabbA[2] < _aabbB[0] + _aabbB[2]) {
					float normalX = -1.0f;
					float normalY = 0.0f;
					s.x -= overlapX;
					wall = 1;
					wallOn = solid;
					[self dispatchSolidImpactFor:s solid:solid normalX:normalX normalY:normalY
						restitution:e];
					if (e > 0.0f && s.velocityX > 0.0f) {
						s.velocityX = -s.velocityX * e;
					}
				} else {
					float normalX = 1.0f;
					float normalY = 0.0f;
					s.x += overlapX;
					wall = -1;
					wallOn = solid;
					[self dispatchSolidImpactFor:s solid:solid normalX:normalX normalY:normalY
						restitution:e];
					if (e > 0.0f && s.velocityX < 0.0f) {
						s.velocityX = -s.velocityX * e;
					}
				}
			}
			[s computeAABB:_aabbA]; // position changed — refresh for the next solid
		}
		grounded |= (tiles & TGContactGround) != 0;
		if (wall == 0) {
			wall = TGWallFromContact(tiles);
		}
		TGFinishContacts(s, wasOnGround, grounded, groundedOn, wasWall, wall, wallOn);
	}
}

/**
 * Circle-vs-solid resolution: pushed out along the contact normal, so the
 * ball bounces off corners naturally. A solid that declares a circle
 * hitbox is resolved as a circle — normal from center to center, no
 * phantom faces or corners — and every other solid keeps the
 * closest-point-on-AABB normal. See the Android twin.
 */
- (void)resolveCircleSolids:(TGSprite *)s
					 inList:(NSArray<TGSprite *> *)list
					 layers:(NSArray<TGTileLayer *> *)layers
					 groups:(NSSet<NSString *> *)groups
{
	BOOL wasOnGround = s.onGround;
	BOOL grounded = NO;
	TGSprite *groundedOn = nil;
	NSInteger wasWall = s.wallSide;
	TGSprite *wallOn = nil;
	float r = [s hitRadius];
	// The level comes first, moving solids on top of it
	NSInteger tiles = [self resolveTileCircle:s layers:layers groups:groups radius:r];
	grounded = (tiles & TGContactGround) != 0;
	NSInteger wall = TGWallFromContact(tiles);
	NSArray<TGSprite *> *nearby = [_broadphase queryShape:s];
	for (TGSprite *solid in nearby) {
		NSString *group = solid.collisionGroup;
		if (solid == s || group == nil || !solid.visible || ![groups containsObject:group]) {
			continue;
		}
		if ([self isBilateralPair:s with:solid groups:groups]) {
			continue; // already resolved once, in resolveBilateralPairs
		}
		// Bounciness belongs to the contact, not to one side of it: the
		// springier of the two surfaces wins, the way Box2D mixes it.
		// Every solid defaults to 0, so a scene that never sets it on a
		// surface behaves exactly as before — but a floor can now be
		// given a bounce of its own without making the ball bouncy
		// everywhere else it touches.
		float e = MAX(s.restitution, solid.restitution);
		float solidOffsetX = [self periodicOffsetFrom:s to:solid];
		[s hitCenter:_centerA];
		float cx = _centerA[0];
		float cy = _centerA[1];
		float nx, ny, penetration;
		if (solid.solidMode == TGSolidContain && solid.circleHitbox) {
			// Inward boundary: keep the ball's center within R - r of the
			// container's. The correcting normal points back toward the
			// center, so the whole tail below (push-out, restitution,
			// grounding on the lower arc, land) works unchanged.
			[self shiftedHitCenter:solid offsetX:solidOffsetX out:_centerB];
			float allowed = [solid hitRadius] - r;
			float dx = cx - _centerB[0];
			float dy = cy - _centerB[1];
			float d2 = dx * dx + dy * dy;
			if (allowed <= 0.0f || d2 <= allowed * allowed) {
				continue; // ball still inside, or it does not fit at all
			}
			float d = sqrtf(d2);
			nx = -dx / d;
			ny = -dy / d;
			penetration = d - allowed;
		} else if (solid.obbHitbox) {
			// Rect that turns with its sprite: the normal comes out
			// perpendicular to the real face, not to a phantom axis
			[self shiftedHitBox:solid offsetX:solidOffsetX out:_boxB];
			if (![self circleAtX:cx y:cy radius:r vsObb:_boxB
								 vx:s.velocityX vy:s.velocityY out:_contact]) {
				continue;
			}
			nx = _contact[0];
			ny = _contact[1];
			penetration = _contact[2];
		} else if (solid.circleHitbox) {
			// Circle vs circle: the normal is the line between the two
			// centers and the overlap is r1 + r2 - d.
			[self shiftedHitCenter:solid offsetX:solidOffsetX out:_centerB];
			float sum = r + [solid hitRadius];
			float dx = cx - _centerB[0];
			float dy = cy - _centerB[1];
			float d2 = dx * dx + dy * dy;
			if (d2 >= sum * sum) {
				continue;
			}
			if (d2 > 1e-6f) {
				float d = sqrtf(d2);
				nx = dx / d;
				ny = dy / d;
				penetration = sum - d;
			} else {
				// concentric — the geometry carries no direction, so pick
				// a fixed one rather than dividing by zero
				nx = 0.0f;
				ny = -1.0f;
				penetration = sum;
			}
		} else {
			[self shiftedAABB:solid offsetX:solidOffsetX out:_aabbB];
			float closestX = MIN(MAX(cx, _aabbB[0]), _aabbB[2]);
			float closestY = MIN(MAX(cy, _aabbB[1]), _aabbB[3]);
			float dx = cx - closestX;
			float dy = cy - closestY;
			float d2 = dx * dx + dy * dy;
			if (d2 >= r * r) {
				continue;
			}
			if (d2 > 1e-6f) {
				float d = sqrtf(d2);
				nx = dx / d;
				ny = dy / d;
				penetration = r - d;
			} else {
				// center inside the solid — push out along the nearest face
				float toLeft = cx - _aabbB[0];
				float toRight = _aabbB[2] - cx;
				float toTop = cy - _aabbB[1];
				float toBottom = _aabbB[3] - cy;
				float minFace = MIN(MIN(toLeft, toRight), MIN(toTop, toBottom));
				nx = (minFace == toLeft) ? -1.0f : (minFace == toRight) ? 1.0f : 0.0f;
				ny = (nx != 0.0f) ? 0.0f : (minFace == toTop) ? -1.0f : 1.0f;
				penetration = minFace + r;
			}
		}
		if (solid.oneWay && solid.solidMode == TGSolidBlock
				&& (ny > -0.7f || s.velocityY < 0.0f)) {
			continue; // one-way: balls only land on the top face
		}
		if (penetration > TGSlop) {
			s.x += nx * penetration;
			s.y += ny * penetration;
		}
		if (TGWallFromNormal(nx) != 0) {
			wall = TGWallFromNormal(nx);
			wallOn = solid;
		}
		[self dispatchSolidImpactFor:s solid:solid normalX:nx normalY:ny
			restitution:e];
		float vn = s.velocityX * nx + s.velocityY * ny;
		if (vn < 0.0f) {
			float bounce = -vn * e;
			if (e > 0.0f && bounce > 40.0f) {
				s.velocityX -= (1.0f + e) * vn * nx;
				s.velocityY -= (1.0f + e) * vn * ny;
			} else {
				s.velocityX -= vn * nx;
				s.velocityY -= vn * ny;
				if (ny < -0.7f) {
					grounded = YES;
					groundedOn = solid;
				}
			}
		}
	}
	TGFinishContacts(s, wasOnGround, grounded, groundedOn, wasWall, wall, wallOn);
}

/**
 * Pins attached sprites to their targets' final positions — after
 * physics and solid resolution, so a tag never lags its owner by a
 * frame, and before collision checks, so an attached hitbox tests at
 * its real position. Chains resolve parent-first via recursion
 * (re-applying a parent is harmless, placement is absolute) and the
 * depth cap breaks accidental cycles.
 */
- (void)finishMotionAndAttachments:(NSArray<TGSprite *> *)list
{
	for (TGSprite *s in list) {
		// Attachments read pose and opacity. Damping only changes velocity.
		[s finishDamping];
		if (s.attachTarget != nil) {
			[self applyAttachment:s depth:0];
		}
	}
}

- (void)applyAttachment:(TGSprite *)s depth:(int)depth
{
	TGSprite *target = s.attachTarget;
	if (target == nil || target == s || target.scene != self) {
		return; // orphaned — keep the last applied state
	}
	if (target.attachTarget != nil && depth < 8) {
		[self applyAttachment:target depth:depth + 1];
	}
	// Opacity inherits even while dragged; parent-first recursion
	// means a chain multiplies down correctly.
	s.attachOpacity = [target effectiveOpacity];
	if (s.dragged) {
		return; // held by a finger — the finger outranks the position
	}
	float ox = s.attachOffsetX;
	float oy = s.attachOffsetY;
	if (s.attachRotate) {
		float rad = target.rotation * (float)M_PI / 180.0f;
		float cosr = cosf(rad);
		float sinr = sinf(rad);
		float rx = ox * cosr - oy * sinr;
		oy = ox * sinr + oy * cosr;
		ox = rx;
		s.rotation = target.rotation;
	}
	float tx = target.x;
	float ty = target.y;
	// Cross-space attach (screenFixed tag on a world sprite, or the
	// reverse): convert the target position into this sprite's space,
	// so the offset stays in the sprite's own coordinates.
	if (s.screenFixed != target.screenFixed) {
		if (s.screenFixed) {
			if (self.worldWrapXEnabled && target.wrapWorldX) {
				float scale = MAX(0.0001f, self.cameraScale);
				float viewCenterX = [self viewOriginX] + self.worldWidth / scale * 0.5f;
				tx = [self nearestWorldX:tx reference:viewCenterX];
			}
			tx = [self worldToScreenX:tx];
			ty = [self worldToScreenY:ty];
		} else {
			tx = [self screenToWorldX:tx];
			ty = [self screenToWorldY:ty];
		}
	}
	s.x = tx + ox;
	s.y = ty + oy;
}

/**
 * AABB overlap test between sprites that declare `collidesWith` groups
 * and visible sprites carrying a matching `collisionGroup`. Fires the
 * collision callback once per overlap-enter (re-fires after separation).
 */
#pragma mark Tile layer solids
// A mover only ever looks at the cells under its own hitbox (plus one
// ring for neighbor checks), so the cost is per contact, not per map.
// The one thing a grid has that a list of sprite solids does not is
// seams: two floor tiles side by side share an edge, and that edge is
// not a face anything can hit. A face is only real when the cell across
// it is not solid — the resolvers below push out through real faces
// only, which is what keeps a rider from snagging on every tile
// boundary it slides across. See the Android twin.

- (NSInteger)resolveTileRect:(TGSprite *)s
				 layers:(NSArray<TGTileLayer *> *)layers
				 groups:(NSSet<NSString *> *)groups
{
	NSInteger contact = 0;
	for (TGTileLayer *layer in layers) {
		if (![layer blocks:groups]) {
			continue;
		}
		float tw = [layer cellWidth];
		float th = [layer cellHeight];
		if (tw <= 0.0f || th <= 0.0f) {
			continue;
		}
		float lx = layer.x;
		float ly = layer.y;
		float e = MAX(s.restitution, layer.restitution);
		[s computeAABB:_aabbA];
		BOOL wrapsLayer = [self wrapsTileLayer:s layer:layer];
		int c0 = (int)floorf((_aabbA[0] - lx) / tw);
		int c1 = (int)floorf((_aabbA[2] - lx) / tw);
		if (!wrapsLayer) {
			c0 = MAX(0, c0);
			c1 = MIN([layer cols] - 1, c1);
		}
		int r0 = MAX(0, (int)floorf((_aabbA[1] - ly) / th));
		int r1 = MIN([layer rows] - 1, (int)floorf((_aabbA[3] - ly) / th));
		for (int row = r0; row <= r1; row++) {
			for (int col = c0; col <= c1; col++) {
				uint8_t flag = [self tileFlag:layer col:col row:row wrapX:wrapsLayer];
				if (flag == 0) {
					continue;
				}
				float bx0 = lx + col * tw;
				float by0 = ly + row * th;
				float bx1 = bx0 + tw;
				float by1 = by0 + th;
				float overlapX = MIN(_aabbA[2], bx1) - MAX(_aabbA[0], bx0);
				float overlapY = MIN(_aabbA[3], by1) - MAX(_aabbA[1], by0);
				if (overlapX <= 0.0f || overlapY <= 0.0f) {
					continue;
				}
				BOOL fromAbove = _aabbA[1] + _aabbA[3] < by0 + by1;
				BOOL fromLeft = _aabbA[0] + _aabbA[2] < bx0 + bx1;
				BOOL vertical;
				if ((flag & TGTileFlagSolid) == 0) {
					// one-way: pass-through except when falling onto the
					// top edge — the rider's bottom was above it last frame
					if (s.velocityY < 0.0f || _aabbA[3] - s.frameDeltaY > by0 + 2.0f) {
						continue;
					}
					fromAbove = YES;
					vertical = YES;
				} else {
					BOOL canY = fromAbove ? ![self tileSolid:layer col:col row:row - 1 wrapX:wrapsLayer] : ![self tileSolid:layer col:col row:row + 1 wrapX:wrapsLayer];
					BOOL canX = fromLeft ? ![self tileSolid:layer col:col - 1 row:row wrapX:wrapsLayer] : ![self tileSolid:layer col:col + 1 row:row wrapX:wrapsLayer];
					if (!canX && !canY) {
						continue; // buried in the middle of a solid block
					}
					vertical = (overlapY <= overlapX && canY) || !canX;
				}
				if (vertical) {
					if (fromAbove) {
						s.y -= overlapY;
						float bounce = (e > 0.0f && s.velocityY > 0.0f) ? s.velocityY * e : 0.0f;
						if (bounce > 40.0f) {
							s.velocityY = -bounce;
						} else {
							if (s.velocityY > 0.0f) {
								s.velocityY = 0.0f;
							}
							contact |= TGContactGround;
						}
					} else {
						s.y += overlapY;
						if (s.velocityY < 0.0f) {
							s.velocityY = (e > 0.0f) ? -s.velocityY * e : 0.0f;
						}
					}
				} else if (fromLeft) {
					s.x -= overlapX;
					contact |= TGContactWallRight;
					if (e > 0.0f && s.velocityX > 0.0f) {
						s.velocityX = -s.velocityX * e;
					}
				} else {
					s.x += overlapX;
					contact |= TGContactWallLeft;
					if (e > 0.0f && s.velocityX < 0.0f) {
						s.velocityX = -s.velocityX * e;
					}
				}
				[s computeAABB:_aabbA]; // position changed — refresh for the next cell
			}
		}
	}
	return contact;
}

- (BOOL)wrapsTileLayer:(TGSprite *)s layer:(TGTileLayer *)layer
{
	return self.worldWrapXEnabled && s.wrapWorldX && !s.screenFixed
		&& [layer spansWorldXFrom:self.worldWrapMinX width:[self worldWrapWidth]];
}

- (uint8_t)tileFlag:(TGTileLayer *)layer col:(int)col row:(int)row wrapX:(BOOL)wrapX
{
	int count = [layer cols];
	int resolvedCol = wrapX ? ((col % count) + count) % count : col;
	return [layer flagAtCol:resolvedCol row:row];
}

- (BOOL)tileSolid:(TGTileLayer *)layer col:(int)col row:(int)row wrapX:(BOOL)wrapX
{
	int count = [layer cols];
	int resolvedCol = wrapX ? ((col % count) + count) % count : col;
	return [layer isSolidCol:resolvedCol row:row];
}

- (NSInteger)resolveTileCircle:(TGSprite *)s
				   layers:(NSArray<TGTileLayer *> *)layers
				   groups:(NSSet<NSString *> *)groups
				   radius:(float)r
{
	NSInteger contact = 0;
	for (TGTileLayer *layer in layers) {
		if (![layer blocks:groups]) {
			continue;
		}
		float tw = [layer cellWidth];
		float th = [layer cellHeight];
		if (tw <= 0.0f || th <= 0.0f) {
			continue;
		}
		float lx = layer.x;
		float ly = layer.y;
		float e = MAX(s.restitution, layer.restitution);
		[s hitCenter:_centerA];
		float cx = _centerA[0];
		float cy = _centerA[1];
		BOOL wrapsLayer = [self wrapsTileLayer:s layer:layer];
		int c0 = (int)floorf((cx - r - lx) / tw);
		int c1 = (int)floorf((cx + r - lx) / tw);
		if (!wrapsLayer) {
			c0 = MAX(0, c0);
			c1 = MIN([layer cols] - 1, c1);
		}
		int r0 = MAX(0, (int)floorf((cy - r - ly) / th));
		int r1 = MIN([layer rows] - 1, (int)floorf((cy + r - ly) / th));
		for (int row = r0; row <= r1; row++) {
			for (int col = c0; col <= c1; col++) {
				uint8_t flag = [self tileFlag:layer col:col row:row wrapX:wrapsLayer];
				if (flag == 0) {
					continue;
				}
				float bx0 = lx + col * tw;
				float by0 = ly + row * th;
				float bx1 = bx0 + tw;
				float by1 = by0 + th;
				float closestX = MIN(MAX(cx, bx0), bx1);
				float closestY = MIN(MAX(cy, by0), by1);
				float dx = cx - closestX;
				float dy = cy - closestY;
				float d2 = dx * dx + dy * dy;
				if (d2 >= r * r) {
					continue;
				}
				float nx, ny, penetration;
				if (d2 > 1e-6f) {
					float d = sqrtf(d2);
					nx = dx / d;
					ny = dy / d;
					penetration = r - d;
				} else {
					// center inside the cell — out through the nearest face
					float toLeft = cx - bx0;
					float toRight = bx1 - cx;
					float toTop = cy - by0;
					float toBottom = by1 - cy;
					float minFace = MIN(MIN(toLeft, toRight), MIN(toTop, toBottom));
					nx = (minFace == toLeft) ? -1.0f : (minFace == toRight) ? 1.0f : 0.0f;
					ny = (nx != 0.0f) ? 0.0f : (minFace == toTop) ? -1.0f : 1.0f;
					penetration = minFace + r;
				}
				// Drop the part of the normal that points into a solid
				// neighbor; what remains is the real face, so measure the
				// overlap against that face instead of the corner
				BOOL cutX = (nx < 0.0f && [self tileSolid:layer col:col - 1 row:row wrapX:wrapsLayer])
					|| (nx > 0.0f && [self tileSolid:layer col:col + 1 row:row wrapX:wrapsLayer]);
				BOOL cutY = (ny < 0.0f && [self tileSolid:layer col:col row:row - 1 wrapX:wrapsLayer])
					|| (ny > 0.0f && [self tileSolid:layer col:col row:row + 1 wrapX:wrapsLayer]);
				if (cutX && cutY) {
					continue;
				}
				if (cutX && ny != 0.0f) {
					ny = (ny < 0.0f) ? -1.0f : 1.0f;
					nx = 0.0f;
					penetration = r - ((ny < 0.0f) ? (by0 - cy) : (cy - by1));
				} else if (cutY && nx != 0.0f) {
					nx = (nx < 0.0f) ? -1.0f : 1.0f;
					ny = 0.0f;
					penetration = r - ((nx < 0.0f) ? (bx0 - cx) : (cx - bx1));
				} else if (cutX || cutY) {
					continue; // the only component pointed into the block
				}
				if (penetration <= 0.0f) {
					continue;
				}
				if ((flag & TGTileFlagSolid) == 0 && (ny > -0.7f || s.velocityY < 0.0f)) {
					continue; // one-way: balls only land on the top face
				}
				if (penetration > TGSlop) {
					s.x += nx * penetration;
					s.y += ny * penetration;
				}
				if (nx < -0.7f) {
					contact |= TGContactWallRight;
				} else if (nx > 0.7f) {
					contact |= TGContactWallLeft;
				}
				float vn = s.velocityX * nx + s.velocityY * ny;
				if (vn < 0.0f) {
					float bounce = -vn * e;
					if (e > 0.0f && bounce > 40.0f) {
						s.velocityX -= (1.0f + e) * vn * nx;
						s.velocityY -= (1.0f + e) * vn * ny;
					} else {
						s.velocityX -= vn * nx;
						s.velocityY -= vn * ny;
						if (ny < -0.7f) {
							contact |= TGContactGround;
						}
					}
				}
				[s hitCenter:_centerA]; // position changed — refresh for the next cell
				cx = _centerA[0];
				cy = _centerA[1];
			}
		}
	}
	return contact;
}

- (float)sweepAgainstTiles:(TGSprite *)s
					layers:(NSArray<TGTileLayer *> *)layers
					groups:(NSSet<NSString *> *)groups
						cx:(float)cx cy:(float)cy dx:(float)dx dy:(float)dy
						hw:(float)hw hh:(float)hh
{
	float earliest = FLT_MAX;
	float minX = MIN(cx, cx + dx) - hw;
	float maxX = MAX(cx, cx + dx) + hw;
	float minY = MIN(cy, cy + dy) - hh;
	float maxY = MAX(cy, cy + dy) + hh;
	for (TGTileLayer *layer in layers) {
		if (![layer blocks:groups]) {
			continue;
		}
		float tw = [layer cellWidth];
		float th = [layer cellHeight];
		if (tw <= 0.0f || th <= 0.0f) {
			continue;
		}
		float lx = layer.x;
		float ly = layer.y;
		BOOL wrapsLayer = [self wrapsTileLayer:s layer:layer];
		int c0 = (int)floorf((minX - lx) / tw);
		int c1 = (int)floorf((maxX - lx) / tw);
		if (!wrapsLayer) {
			c0 = MAX(0, c0);
			c1 = MIN([layer cols] - 1, c1);
		}
		int r0 = MAX(0, (int)floorf((minY - ly) / th));
		int r1 = MIN([layer rows] - 1, (int)floorf((maxY - ly) / th));
		for (int row = r0; row <= r1; row++) {
			for (int col = c0; col <= c1; col++) {
				uint8_t flag = [self tileFlag:layer col:col row:row wrapX:wrapsLayer];
				if (flag == 0) {
					continue;
				}
				float bx0 = lx + col * tw;
				float by0 = ly + row * th;
				if (![self sweptHitFromX:cx y:cy dx:dx dy:dy
									minX:bx0 - hw minY:by0 - hh
									maxX:bx0 + tw + hw maxY:by0 + th + hh]) {
					continue;
				}
				float t = _sweptResult[0];
				if (t <= 0.0f || t >= earliest) {
					continue; // already touching, or a later face than one found
				}
				BOOL onX = _sweptResult[1] == 0.0f;
				if ((flag & TGTileFlagSolid) == 0) {
					if (onX || dy <= 0.0f || s.velocityY < 0.0f) {
						continue; // one-way: only a fall onto the top face counts
					}
				} else if (onX) {
					if (dx > 0.0f ? [self tileSolid:layer col:col - 1 row:row wrapX:wrapsLayer] : [self tileSolid:layer col:col + 1 row:row wrapX:wrapsLayer]) {
						continue; // an internal seam, not a wall
					}
				} else if (dy > 0.0f ? [self tileSolid:layer col:col row:row - 1 wrapX:wrapsLayer] : [self tileSolid:layer col:col row:row + 1 wrapX:wrapsLayer]) {
					continue;
				}
				earliest = t;
			}
		}
	}
	return earliest;
}

/**
 * Fires the collision callback once per overlap-enter and the
 * collision-end callback once per separation (also when the contact
 * partner is hidden, removed from the scene, or stops matching the
 * groups) — the enter/exit contact lifecycle of Unity/Godot triggers,
 * minus a per-frame "stay" that would need bridge traffic.
 */
- (void)checkCollisions:(NSArray<TGSprite *> *)list
{
	BOOL indexed = NO;
	for (TGSprite *s in list) {
		NSSet<NSString *> *groups = s.collidesWith;
		if (groups.count == 0 || !s.visible) {
			// hidden or de-configured mid-contact: everything separates
			[self endAllCollisions:s];
			continue;
		}
		// Attachments and wrapping can teleport sprites after resolution.
		// Reindex only when a visible sprite actually needs a contact query.
		if (!indexed) {
			[_broadphase rebuild:_tagged wrapWidth:[self worldWrapWidth]];
			indexed = YES;
		}
		NSArray<TGSprite *> *nearby = s.swept ? [_broadphase querySwept:s] : [_broadphase queryShape:s];
		for (TGSprite *other in nearby) {
			NSString *group = other.collisionGroup;
			if (other == s || group == nil || !other.visible || ![groups containsObject:group]) {
				continue;
			}
			if ([self pairOverlaps:s with:other]) {
				if (![s.colliding containsObject:other]) {
					[s.colliding addObject:other];
					id<TGSpriteEventListener> listener = s.eventListener;
					if (listener != nil) {
						[listener sprite:s collidedWith:other];
					}
				}
			} else if ([s.colliding containsObject:other]) {
				[s.colliding removeObject:other];
				fireCollisionEnd(s, other);
			}
		}
		// Contacts the loop above can no longer see: partner left the
		// scene, went invisible, the group filter changed, or it moved out
		// of the broadphase neighborhood (not stamped by the query above —
		// then it cannot overlap, the exact test is the net).
		if (s.colliding.count > 0) {
			int stamp = [_broadphase stamp];
			NSMutableArray<TGSprite *> *stale = nil;
			for (TGSprite *other in s.colliding) {
				NSString *group = other.collisionGroup;
				if (other.scene != self || !other.visible
						|| group == nil || ![groups containsObject:group]
						|| (other.broadphaseStamp != stamp && ![self pairOverlaps:s with:other])) {
					if (stale == nil) {
						stale = [NSMutableArray array];
					}
					[stale addObject:other];
				}
			}
			for (TGSprite *other in stale) {
				[s.colliding removeObject:other];
				fireCollisionEnd(s, other);
			}
		}
	}
}

/** Exact overlap test for a collidesWith pair, swept when s is swept. */
- (BOOL)pairOverlaps:(TGSprite *)s with:(TGSprite *)other
{
	float otherOffsetX = [self periodicOffsetFrom:s to:other];
	return [self shapesOverlap:s with:other offsetX:otherOffsetX]
		|| (s.swept && [self sweptShapesOverlap:s with:other offsetX:otherOffsetX]);
}

/** Separates every tracked contact of a sprite (hidden/de-configured). */
- (void)endAllCollisions:(TGSprite *)s
{
	if (s.colliding.count == 0) {
		return;
	}
	NSArray<TGSprite *> *contacts = [s.colliding allObjects];
	[s.colliding removeAllObjects];
	for (TGSprite *other in contacts) {
		fireCollisionEnd(s, other);
	}
}

static void fireCollisionEnd(TGSprite *s, TGSprite *other)
{
	id<TGSpriteEventListener> listener = s.eventListener;
	if (listener != nil) {
		[listener sprite:s separatedFrom:other];
	}
}

- (TGSprite *)hitTestX:(float)x y:(float)y
{
	return [self hitTestX:x y:y surface:CGPointMake([self worldToScreenX:x], [self worldToScreenY:y])];
}

- (TGSprite *)hitTestX:(float)x y:(float)y surface:(CGPoint)surface
{
	NSArray<TGSprite *> *list = [self snapshot];
	for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
		TGSprite *s = list[i];
		if (s.screenFixed) {
			if ([s hitTestPointX:(float)surface.x y:(float)surface.y]) return s;
			continue;
		}
		float hitX = (self.worldWrapXEnabled && s.wrapWorldX) ? [self nearestWorldX:x reference:s.x] : x;
		if ([s hitTestPointX:hitX y:y]) {
			return s;
		}
	}
	return nil;
}

@end
