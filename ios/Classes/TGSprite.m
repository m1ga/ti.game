#import "TGSprite.h"
#import "TGAnimation.h"
#import "TGPath.h"
#import "TGScene.h"
#import "TGSkidTrail.h"
#import "TGSpriteSheet.h"
#import "TGTween.h"
#import <float.h>
#import <math.h>
#import <stdatomic.h>

static _Atomic int TGIdleSequence = 0;
static const NSTimeInterval TGImpactRearmDelay = 0.1;
static const NSTimeInterval TGImpactTimeEpsilon = 1e-9;

@interface TGImpactGate : NSObject {
@public
	BOOL armed;
	NSTimeInterval lastSeenPhysicsTime;
}
@end

@implementation TGImpactGate
- (instancetype)init
{
	if (self = [super init]) {
		armed = YES;
		lastSeenPhysicsTime = -DBL_MAX;
	}
	return self;
}
@end

@implementation TGCarDynamics
@end

@implementation TGSprite {
	// Applied acceleration for the post-contact damping decision; render thread only.
	float _driveX, _driveY, _driveTolerance;
	// Idle wobble state (render thread only)
	float _idlePhase;
	double _idleTime;
	float _idleAppliedRot;
	float _idleAppliedX;
	float _idleAppliedY;

	// Skid mark state (render thread only)
	float _lastTireX[2];
	float _lastTireY[2];
	BOOL _skidActive;

	// Animation state, guarded by @synchronized(self)
	NSMutableDictionary<NSString *, TGAnimation *> *_animations;
	TGAnimation *_currentAnimation;
	// Keep long-running loops aligned with the elapsed time supplied by the
	// renderer; float accumulation can drift by whole animation frames.
	double _animationTime;
	BOOL _playing;
	atomic_bool _animationActive;
	// Chained follow-ups (play:then:): each queued name auto-plays as
	// the previous non-looping animation finishes.
	NSMutableArray<NSString *> *_animationQueue;

	// Path follow scratch buffer (render thread only)
	float _pathOut[3];

	// Active tweens, guarded by @synchronized(_tweens)
	NSMutableArray<TGTween *> *_tweens;
	atomic_bool _tweensActive;

	// Physical-impact gates (render thread only; allocated on first contact).
	NSMapTable<TGSprite *, TGImpactGate *> *_impactGates;
	NSUInteger _impactPruneThreshold;
	atomic_bool _impactGatesStale;
}

- (instancetype)init
{
	if (self = [super init]) {
		_scaleX = 1.0f;
		_scaleY = 1.0f;
		_anchorX = 0.5f;
		_anchorY = 0.5f;
		_opacity = 1.0f;
		_attachOpacity = 1.0f;
		_tintR = 1.0f;
		_tintG = 1.0f;
		_tintB = 1.0f;
		_flashR = 1.0f;
		_flashG = 1.0f;
		_flashB = 1.0f;
		_glowOpacity = 1.0f;
		_glowR = 1.0f;
		_glowG = 1.0f;
		_glowB = 1.0f;
		_visible = YES;
		_touchEnabled = YES;
		_impactThreshold = 40.0f;
		_impactPruneThreshold = 16;
		_carryRiders = YES;
		_hitboxScale = 1.0f;
		_hitboxScaleX = 1.0f;
		_hitboxScaleY = 1.0f;
		_scrollFactor = 1.0f;
		_steeringResponse = 90;
		_enginePower = 600.0f;
		_maxSpeed = 500.0f;
		_mass = 1.0f;
		_turnRate = 200.0f;
		_maxSteeringAngle = 30.0f;
		_grip = 4.0f;
		_drag = 0.6f;
		_idleRotation = 3.0f;
		_idleMovement = 4.0f;
		_idleSpeed = 1.0f;
		_idlePhase = atomic_fetch_add(&TGIdleSequence, 1) * 1.7f;
		_colliding = [NSMutableSet set];
		_animations = [NSMutableDictionary dictionary];
		_animationQueue = [NSMutableArray array];
		_tweens = [NSMutableArray array];
		atomic_init(&_tweensActive, false);
		atomic_init(&_animationActive, false);
		atomic_init(&_impactGatesStale, false);
	}
	return self;
}

- (void)updateSolidImpactListening:(BOOL)listening
{
	self.solidImpactListening = listening;
	if (!listening) {
		[self markImpactGatesStale];
	}
}

- (void)markImpactGatesStale
{
	atomic_store(&_impactGatesStale, true);
}

- (void)consumeImpactGatesStaleForScene:(TGScene *)scene
{
	if (!atomic_load(&_impactGatesStale) || self.scene != scene) {
		return;
	}
	@synchronized (self) {
		if (self.scene != scene || !atomic_exchange(&_impactGatesStale, false)) {
			return;
		}
		[_impactGates removeAllObjects];
		_impactGates = nil;
		_impactPruneThreshold = 16;
	}
}

- (BOOL)shouldEmitSolidImpactWith:(TGSprite *)other
						 speed:(float)speed
				   physicsTime:(NSTimeInterval)physicsTime
						 scene:(TGScene *)scene
{
	if (self.scene != scene || !self.solidImpactListening) {
		return NO;
	}
	@synchronized (self) {
		if (self.scene != scene || !self.solidImpactListening) {
			return NO;
		}
		if (atomic_exchange(&_impactGatesStale, false)) {
			[_impactGates removeAllObjects];
			_impactGates = nil;
			_impactPruneThreshold = 16;
		}
		if (_impactGates == nil) {
			_impactGates = [NSMapTable
				mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
				valueOptions:NSPointerFunctionsStrongMemory];
		}
		TGImpactGate *gate = [_impactGates objectForKey:other];
		if (gate == nil) {
			gate = [[TGImpactGate alloc] init];
			[_impactGates setObject:gate forKey:other];
		}
		if (!gate->armed
				&& physicsTime - gate->lastSeenPhysicsTime
					> TGImpactRearmDelay + TGImpactTimeEpsilon) {
			gate->armed = YES;
		}
		gate->lastSeenPhysicsTime = physicsTime;

		float threshold = MAX(0.0f, self.impactThreshold);
		BOOL emit = speed > 0.0f && speed >= threshold && gate->armed;
		if (emit) {
			gate->armed = NO;
		}

		if (_impactGates.count > _impactPruneThreshold) {
			NSMutableArray<TGSprite *> *stale = nil;
			for (TGSprite *key in _impactGates.keyEnumerator) {
				TGImpactGate *candidate = [_impactGates objectForKey:key];
				BOOL separated = physicsTime - candidate->lastSeenPhysicsTime
					> TGImpactRearmDelay + TGImpactTimeEpsilon;
				if (key.scene != scene || separated) {
					if (stale == nil) {
						stale = [NSMutableArray array];
					}
					[stale addObject:key];
				}
			}
			for (TGSprite *key in stale) {
				[_impactGates removeObjectForKey:key];
			}
			_impactPruneThreshold = MAX(16, _impactGates.count + 16);
		}
		return emit;
	}
}

- (float)drawWidth
{
	float w = self.width;
	if (w > 0.0f) {
		return w;
	}
	TGSpriteSheet *s = self.sheet;
	return (s != nil) ? [s frameWidth:self.frame] : 0.0f;
}

- (float)drawHeight
{
	float h = self.height;
	if (h > 0.0f) {
		return h;
	}
	TGSpriteSheet *s = self.sheet;
	return (s != nil) ? [s frameHeight:self.frame] : 0.0f;
}

- (void)addAnimation:(TGAnimation *)animation named:(NSString *)name
{
	@synchronized (self) {
		_animations[name] = animation;
	}
}

- (BOOL)play:(NSString *)name
{
	return [self play:name then:nil];
}

- (BOOL)play:(NSString *)name then:(NSArray<NSString *> *)chain
{
	@synchronized (self) {
		TGAnimation *a = _animations[name];
		if (a == nil || a.frameCount == 0) {
			return NO;
		}
		[_animationQueue removeAllObjects];
		if (chain != nil) {
			[_animationQueue addObjectsFromArray:chain];
		}
		_currentAnimation = a;
		_animationTime = 0.0f;
		_playing = YES;
		self.frame = a.frames[0];
		atomic_store_explicit(&_animationActive, true, memory_order_release);
		return YES;
	}
}

- (void)stopAnimation
{
	@synchronized (self) {
		_playing = NO;
		[_animationQueue removeAllObjects];
		atomic_store_explicit(&_animationActive, false, memory_order_release);
	}
}

- (NSString *)currentAnimationName
{
	@synchronized (self) {
		return _currentAnimation.name;
	}
}

- (void)addTween:(TGTween *)tween
{
	[tween captureStartValues:self];
	@synchronized (_tweens) {
		[_tweens addObject:tween];
		atomic_store_explicit(&_tweensActive, true, memory_order_release);
	}
}

- (void)clearTweens
{
	@synchronized (_tweens) {
		[_tweens removeAllObjects];
		atomic_store_explicit(&_tweensActive, false, memory_order_release);
	}
}

- (void)clearPositionTweens
{
	@synchronized (_tweens) {
		NSIndexSet *positionTweens = [_tweens indexesOfObjectsPassingTest:
			^BOOL(TGTween *t, NSUInteger idx, BOOL *stop) {
				return t.toX != nil || t.toY != nil;
			}];
		[_tweens removeObjectsAtIndexes:positionTweens];
		atomic_store_explicit(&_tweensActive, _tweens.count != 0, memory_order_release);
	}
}

- (void)update:(float)dt
{
	_driveX = _driveY = _driveTolerance = 0.0f;
	// Check each tick so a new path, tween or force wakes the sprite immediately.
	// A disabled idle effect still needs one update to unwind its last offset.
	if (!self.carMode && self.velocityX == 0 && self.velocityY == 0 && self.angularVelocity == 0
			&& self.thrust == 0 && self.gravity == 0 && self.gravityX == 0 && self.wrapShift == 0
			&& !self.path && self.flashRemaining <= 0
			&& !atomic_load_explicit(&_animationActive, memory_order_acquire)
			&& !atomic_load_explicit(&_tweensActive, memory_order_acquire)
			&& !self.idleAnimation && _idleAppliedRot == 0 && _idleAppliedX == 0 && _idleAppliedY == 0) {
		_contactYaw = 0;
		self.frameAccelX = self.frameAccelY = self.frameDeltaX = self.frameDeltaY = 0;
		return;
	}
	float startX = self.x;
	float startY = self.y;
	float startVelocityX = self.velocityX;
	float startVelocityY = self.velocityY;
	if (self.carMode) {
		[self updateCar:dt];
	} else if (_contactYaw != 0.0f) {
		_contactYaw = 0.0f;
	}
	float angularVelocity = self.angularVelocity;
	if (angularVelocity != 0.0f) {
		self.rotation += angularVelocity * dt;
	}
	float thrust = self.thrust;
	if (thrust != 0.0f) {
		float rad = self.rotation * (float)M_PI / 180.0f;
		float ax = sinf(rad) * thrust;
		float ay = -cosf(rad) * thrust;
		_driveX += ax;
		_driveY += ay;
		_driveTolerance += fabsf(thrust);
		float velocityX = self.velocityX + ax * dt;
		float velocityY = self.velocityY + ay * dt;
		float speed = sqrtf(velocityX * velocityX + velocityY * velocityY);
		float maxSpeed = self.maxSpeed;
		if (speed > maxSpeed && speed > 0.0f) {
			velocityX *= maxSpeed / speed;
			velocityY *= maxSpeed / speed;
		}
		self.velocityX = velocityX;
		self.velocityY = velocityY;
	}
	// Semi-implicit Euler: accelerate first, then move
	float gravity = self.gravity;
	if (gravity != 0.0f) {
		self.velocityY += gravity * dt;
		_driveY += gravity;
		_driveTolerance += fabsf(gravity);
	}
	float gravityX = self.gravityX;
	if (gravityX != 0.0f) {
		self.velocityX += gravityX * dt;
		_driveX += gravityX;
		_driveTolerance += fabsf(gravityX);
	}
	// Ignore cancellation residue at float precision, relative to the inputs.
	_driveTolerance *= 1e-6f;
	float linearDamping = self.linearDamping;
	if (linearDamping > 0.0f && (self.velocityX != 0.0f || self.velocityY != 0.0f)) {
		// Clamped so a long frame can't reverse the sprite instead of slowing it
		float keep = 1.0f - MIN(1.0f, linearDamping * dt);
		float dvx = self.velocityX * keep;
		float dvy = self.velocityY * keep;
		BOOL coasting = _driveX * _driveX + _driveY * _driveY <= _driveTolerance * _driveTolerance;
		if (coasting && dvx * dvx + dvy * dvy < 16.0f) {
			dvx = 0.0f; // under 4 px/s: invisible, so stop for real
			dvy = 0.0f;
		}
		self.velocityX = dvx;
		self.velocityY = dvy;
	}
	float fallCap = self.maxFallSpeed;
	if (fallCap > 0.0f && self.velocityY > fallCap) {
		self.velocityY = fallCap; // terminal velocity, downward only
	}
	self.frameAccelX = self.velocityX - startVelocityX;
	self.frameAccelY = self.velocityY - startVelocityY;
	float velocityX = self.velocityX;
	if (velocityX != 0.0f) {
		self.x += velocityX * dt;
	}
	float velocityY = self.velocityY;
	if (velocityY != 0.0f) {
		self.y += velocityY * dt;
	}
	float wrapShift = self.wrapShift;
	BOOL sceneWrapX = self.wrapWorldX && self.scene != nil && self.scene.worldWrapXEnabled;
	if (!sceneWrapX && wrapShift > 0.0f && self.x < self.wrapX) {
		self.x += wrapShift;
		startX += wrapShift; // teleport, not movement — keep it out of frameDelta
	} else if (!sceneWrapX && wrapShift < 0.0f && self.x > self.wrapX) {
		self.x += wrapShift;
		startX += wrapShift;
	}
	// Path following overrides the position absolutely; between the
	// startX capture and the frameDelta computation, so path platforms
	// still carry their riders.
	TGPath *p = self.path;
	if (p != nil) {
		float pathOffsetX = 0.0f;
		if (sceneWrapX && !self.screenFixed) {
			// Align the cursor before advancing, preserving steps longer
			// than half a world instead of reversing their direction.
			[p advance:0.0f out:_pathOut];
			pathOffsetX = [self.scene nearestWorldX:_pathOut[0] reference:startX] - _pathOut[0];
		}
		BOOL pathFinished = [p advance:dt out:_pathOut];
		self.x = _pathOut[0] + pathOffsetX;
		self.y = _pathOut[1];
		if (p.rotate) {
			self.rotation = _pathOut[2];
		}
		if (pathFinished) {
			self.path = nil;
			id<TGSpriteEventListener> pathListener = self.eventListener;
			if (pathListener != nil) {
				[pathListener spritePathComplete:self];
			}
		}
	}
	float flashLeft = self.flashRemaining;
	if (flashLeft > 0.0f) {
		self.flashRemaining = MAX(0.0f, flashLeft - dt);
	}
	[self updateAnimation:dt];
	[self updateTweens:dt];
	[self updateIdle:dt];
	self.frameDeltaX = self.x - startX;
	self.frameDeltaY = self.y - startY;
}

/**
 * Idle wobble: three slightly detuned sine waves (rotation, x, y) give an
 * organic float instead of a metronome. Only the CHANGE in offset is
 * applied each frame, so the base transform stays writable underneath.
 */
- (void)updateIdle:(float)dt
{
	float newRot = 0.0f;
	float newX = 0.0f;
	float newY = 0.0f;
	if (self.idleAnimation && (self.idleRotation != 0.0f || self.idleMovement != 0.0f)) {
		_idleTime += dt;
		float w = (float)(M_PI * 2.0) * self.idleSpeed;
		newRot = self.idleRotation * (float)sin(_idleTime * w * 0.50f + _idlePhase);
		newX = self.idleMovement * 0.6f * (float)sin(_idleTime * w * 0.37f + _idlePhase * 1.3f);
		newY = self.idleMovement * (float)sin(_idleTime * w * 0.43f + _idlePhase * 2.1f);
	} else if (_idleAppliedRot == 0.0f && _idleAppliedX == 0.0f && _idleAppliedY == 0.0f) {
		return;
	}
	self.rotation += newRot - _idleAppliedRot;
	self.x += newX - _idleAppliedX;
	self.y += newY - _idleAppliedY;
	_idleAppliedRot = newRot;
	_idleAppliedX = newX;
	_idleAppliedY = newY;
}

/** Scene calls this after solid resolution, when blocked motion is known. */
- (void)finishDamping
{
	if (self.linearDamping <= 0.0f) {
		return;
	}
	float vx = self.velocityX;
	float vy = self.velocityY;
	// Rect walls retain inward velocity for held-button movement. It is
	// blocked motion, so exclude it from the tangential rest decision.
	BOOL blockedX = (self.wallSide == 1 && vx > 0.0f) || (self.wallSide == -1 && vx < 0.0f);
	if (blockedX) {
		vx = 0.0f;
	}
	float speed2 = vx * vx + vy * vy;
	if (speed2 >= 16.0f) {
		return;
	}
	float work = vx * _driveX + vy * _driveY;
	if (work <= 0.0f || work * work <= _driveTolerance * _driveTolerance * speed2) {
		if (!blockedX) {
			self.velocityX = 0.0f;
		}
		self.velocityY = 0.0f;
	}
}

static double TGCorneringTraction(double load)
{
	// Smooth the transition from full grip to the acceleration cap over 80–120% load.
	const double transition = 0.2;
	if (load <= 1.0 - transition) return 1.0;
	double margin = fmax(0.0, 1.0 + transition - load);
	return (1.0 - margin * margin / (4.0 * transition)) / load;
}

// Integrate body motion and wheel slip together at up to 1/120 s per step.
- (void)updateDynamicCar:(float)dt state:(TGCarDynamics *)d
{
	// Snapshot inputs once. Only the physics thread integrates the wheel and steering.
	double heading = self.rotation * M_PI / 180;
	double vx = self.velocityX, vy = self.velocityY;
	double top = fmax(0, self.maxSpeed), base = self.wheelbase;
	double sideLimit = self.maxLateralAcceleration;
	if (sideLimit <= 0) sideLimit = 600;
	double driveLimit = self.maxLongitudinalAcceleration;
	if (driveLimit <= 0) driveLimit = sideLimit;
	double response = self.steeringResponse * .001, assist = self.counterSteerAssist;
	double command = fmax(-1, fmin(1, self.throttle));
	double motor = command * self.enginePower, brake = self.brakePower;
	double pedal = motor;
	double input = fmax(-1, fmin(1, self.steering)), rate = self.turnRate * M_PI / 180;
	double lock = fmin(89, self.maxSteeringAngle) * M_PI / 180;
	double recovery = fmax(0, self.grip), rolling = fmax(0, self.drag);
	BOOL control = self.tractionControl;
	NSArray<NSNumber *> *w = self.wheelContacts;
	double steer = d.actualSteering, yawBias = d->yawBias, excess = d->excess;
	double fx = sin(heading), fy = -cos(heading);
	double u = vx * fx + vy * fy, v = vy * fx - vx * fy;
	double ax = 0, usage = 0, slip = 0;
	BOOL active = NO, spinning = NO;
	int count = (int)fmax(1, ceil(dt * 120.0 - 1e-5));
	double h = dt / count;
	// Contact weights and time constants stay fixed across physics substeps.
	double wheel[16];
	double driveCapacity = driveLimit, brakeCapacity = driveLimit, loss = rolling;
	if (w != nil) {
		driveCapacity = brakeCapacity = loss = 0;
		for (int k = 0; k < 16; k += 4) {
			wheel[k] = driveLimit * w[k].doubleValue;
			wheel[k + 1] = driveLimit * w[k + 1].doubleValue;
			wheel[k + 2] = sideLimit * w[k + 2].doubleValue;
			wheel[k + 3] = w[k + 3].doubleValue;
			driveCapacity += .25 * wheel[k];
			brakeCapacity += .25 * wheel[k + 1];
			loss += .25 * wheel[k + 3];
		}
	}
	double steerBlend = response > 0 ? 1 - exp(-h / response) : 1;
	double rollingFactor = exp(-loss * h);
	double slipBlend = 1 - exp(-24 * h);
	for (int step = 0; step < count; step++) {
		double speed = hypot(u, v);
		double correction = atan2(v, fmax(15, fabs(u))) * u / fmax(15, speed);
		// Leave ordinary cornering slip alone. Blend in countersteer
		// from about 7 to 14 degrees instead of opposing every turn.
		double blend = fmin(1, fmax(0, (fabs(correction) - .12) / .12));
		double target = fmax(-1, fmin(1, input + assist * blend * correction / fmax(.1, lock)));
		steer += (target - steer) * steerBlend;
		double yaw = base > 0 ? u * tan(steer * lock) / base
			: rate * steer * fmax(-1, fmin(1, u / fmax(1, top * .25)));
		// Split tire slip between chassis yaw and lateral force. Preserve
		// slow steering and let the friction ellipse take over at high load.
		// At steady speed, grip * lateral velocity balances this offset.
		double offset = 0;
		if (base > 0 && u > 0 && yaw != 0) {
			double speedShare = fmin(1, u * u / fmax(1, 2 * sideLimit * base));
			double loadRatio = u * yaw / sideLimit;
			double rateLimit = .22 * recovery;
			double slipRate = fmax(-rateLimit, fmin(rateLimit, .8 * speedShare * yaw));
			offset = .5 * slipRate / (1 + 2 * loadRatio * loadRatio);
		}
		double demand = u * (yaw - offset) - recovery * v;
		// A held brake becomes reverse drive only after crossing rest.
		BOOL braking = command * u < 0;
		pedal = braking && brake > 0 ? command * brake : motor;
		int channel = braking ? 1 : 0;
		double capacity = braking ? brakeCapacity : driveCapacity;
		// Rolling branch: static traction takes the request up to the peak.
		// Beyond it, integrate excess wheel speed with equivalent inertia and
		// a rev limiter. A regularized denominator also works at standstill.
		double direction = pedal < 0 ? -1 : 1;
		double request = fabs(pedal);
		double scale = fmax(12, fabs(u));
		double peak = .12, residual = .75;
		active = control && !braking && request > 0 && (request > capacity || fabs(excess) > peak * scale);
		if (active) request = fmin(request, capacity);
		if (excess * pedal <= 0 || (active && fabs(excess) > peak * scale)) excess *= exp(-32 * h);
		double over = fmax(0, fabs(excess) / scale - peak);
		double mu = residual + (1 - residual) / (1 + 5 * over);
		double transmitted = fmin(request, capacity * mu);
		if (request > capacity || (over > 0 && request > transmitted)) {
			excess += direction * (request - transmitted) * h * 3;
		} else {
			double equilibrium = direction * peak * scale * request / fmax(.001, capacity);
			excess += (equilibrium - excess) * slipBlend;
		}
		double margin = braking ? fabs(u) : fmax(0, top - fabs(u));
		excess = fmax(-margin, fmin(margin, excess));
		// Equal quarter loads. Project each requested pair onto its own
		// friction ellipse before summing force and moment about the center.
		double ay = 0, moment = 0;
		ax = 0;
		usage = 0;
		for (int k = 0; k < 16; k += 4) {
			double cx = w == nil ? driveLimit : wheel[k + channel];
			double cy = w == nil ? sideLimit : wheel[k + 2];
			double dragAtWheel = w == nil ? rolling : wheel[k + 3];
			double x = capacity > 0 ? direction * transmitted * cx / capacity : 0;
			double y = cy > 0 ? demand : 0;
			double load = hypot(cx > 0 ? x / cx : 0, cy > 0 ? y / cy : 0);
			double factor = 1 / fmax(1, load);
			x *= factor;
			y *= factor;
			usage += .25 * fmin(1, load);
			ax += .25 * x;
			ay += .25 * y;
			moment += ((k & 4) == 0 ? .35 : -.35) * (x - dragAtWheel * u)
				+ (k < 8 ? .5 : -.5) * y;
		}
		// Resolve a brake-to-reverse crossing with the remaining fraction.
		double next = u + ax * h;
		if (braking && u * next < 0) {
			double rest = h + u / ax;
			double reverse = driveLimit;
			if (w != nil) reverse *= .25 * (w[0].doubleValue + w[4].doubleValue + w[8].doubleValue + w[12].doubleValue);
			double ratio = fmin(1, fabs(ay / sideLimit));
			next = direction * fmin(fabs(motor), reverse) * rest * sqrt(1 - ratio * ratio);
			excess = 0;
		}
		// Cornering can reduce delivered torque even below the straight-line
		// limit. TCS also suppresses the resulting wheel overspeed here.
		if (control && !braking && request > fabs(ax) + 1e-6) active = YES;
		if (!braking && !control && request > fabs(ax) && capacity >= request) {
			excess += direction * (request - fabs(ax)) * h * 3;
			excess = fmax(-margin, fmin(margin, excess));
		}
		u = fmax(-top * .4, next * rollingFactor);
		// Rotate momentum rather than adding centripetal energy. A sideways
		// impact at rest instead dissipates lateral speed through friction.
		speed = hypot(u, v);
		double turn = 0;
		if (fabs(u) > .001 && speed > .001) {
			turn = fmin(1, fabs(u) / fmax(.001, fabs(ay * h))) * ay * h / speed * (u < 0 ? -1 : 1);
			if (yaw == 0 && fabs(turn) > fabs(atan2(v, fabs(u)))) turn = atan2(-v, fabs(u)) * (u < 0 ? -1 : 1);
		} else {
			v += fmax(-fabs(v), fmin(fabs(v), ay * h));
		}
		double supported = fabs(demand) > .001 ? fmin(1, fabs(ay / demand)) : 1;
		yawBias = base > 0 ? fmax(-5, fmin(5, (yawBias + moment * h / base) / (1 + (1.1 + recovery) * h))) : 0;
		double body = ((yaw + offset) * sqrt(supported) + yawBias) * h;
		heading += body;
		double delta = body - turn;
		double old = u;
		u = u * cos(delta) + v * sin(delta);
		v = v * cos(delta) - old * sin(delta);
		speed = hypot(u, v);
		if (speed > top) {
			u *= top / speed;
			v *= top / speed;
		}
		u = fmax(-top * .4, u);
	}
	excess = fmax(-top - u, fmin(top - u, excess));
	slip = fmin(1, fabs(excess) / fmax(12, fabs(u)));
	spinning = slip > .125 && excess * pedal > 0 && pedal * u >= 0;
	d->yawBias = yawBias;
	d->excess = excess;
	d.forwardSpeed = (float)u;
	d.lateralSpeed = (float)v;
	d.wheelSpeed = (float)(u + excess);
	d.wheelSlip = (float)slip;
	d.driftAngle = (float)(atan2(v, fmax(.001, fabs(u))) * 180 / M_PI);
	d.tractionUsage = (float)usage;
	d.effectiveAcceleration = (float)ax;
	d.actualSteering = (float)steer;
	d.wheelSpinning = spinning;
	d.tractionControlActive = active;
	fx = sin(heading);
	fy = -cos(heading);
	self.rotation = (float)(heading * 180 / M_PI);
	self.velocityX = (float)(fx * u - fy * v);
	self.velocityY = (float)(fy * u + fx * v);
	_driveX += (float)(fx * ax);
	_driveY += (float)(fy * ax);
	_driveTolerance += (float)fabs(ax);

	NSArray *gears = self.gearSpeeds;
	if (gears) [self updateGears:(float)u speeds:gears];
	float threshold = self.skidThreshold > 0 ? self.skidThreshold : fmaxf(.001f, self.maxSpeed * .2f);
	self.drifting = fabs(v) > threshold;
	if (self.skidMarks) [self emitSkidMarksFwdX:(float)fx fwdY:(float)fy rightX:(float)-fy rightY:(float)fx
			vLateral:spinning ? threshold * 2 : (float)v threshold:threshold];
}

/**
 * Arcade top-down car model — see the Android twin for the full physics
 * commentary. Finite lateral grip is what makes the car drift.
 */
- (void)updateCar:(float)dt
{
	TGCarDynamics *dynamic = self.dynamics;
	if (dynamic) {
		_contactYaw = 0;
		[self updateDynamicCar:dt state:dynamic];
		return;
	}
	float rad = self.rotation * (float)M_PI / 180.0f;
	float fwdX = sinf(rad);
	float fwdY = -cosf(rad);
	float rightX = -fwdY;
	float rightY = fwdX;

	float velocityX = self.velocityX;
	float velocityY = self.velocityY;
	float vForward = velocityX * fwdX + velocityY * fwdY;
	float vLateral = velocityX * rightX + velocityY * rightY;
	float oldForward = vForward;
	float oldLateral = vLateral;

	float maxSpeed = self.maxSpeed;
	float base = self.wheelbase;
	float limit = base > 0.0f ? self.maxLateralAcceleration : 0.0f;
	if (base == 0.0f) {
		float steerFactor = MAX(-1.0f, MIN(1.0f, vForward / (maxSpeed * 0.25f)));
		self.rotation += self.steering * self.turnRate * steerFactor * dt;
	}

	float motor = self.throttle * self.enginePower;
	float resistance = self.drag, lateral = self.grip;
	NSArray<NSNumber *> *wheels = self.wheelContacts;
	if (wheels != nil && base > 0.0f) {
		// FL, FR, RL, RR. Sum equal quarter loads and moments about the center.
		// Lever arms in wheelbase units. Assume a track width of 70% of the wheelbase.
		const float halfTrack = 0.35f, halfWheelbase = 0.5f;
		const float maxYawRate = 5.0f, yawDamping = 1.1f; // rad/s and 1/s
		float drive = 0, rolling = 0, adhesion = 0, torque = 0;
		int pedal = motor * vForward < 0 ? 1 : 0;
		for (int k = 0; k < 16; k += 4) {
			float power = motor * wheels[k + pedal].floatValue;
			float friction = wheels[k + 2].floatValue;
			float loss = wheels[k + 3].floatValue;
			float side = (k & 4) == 0 ? -1.0f : 1.0f;
			float axle = k < 8 ? 1.0f : -1.0f;
			drive += power;
			rolling += loss;
			adhesion += friction;
			torque -= side * halfTrack * (power - loss * vForward)
				+ axle * halfWheelbase * friction * lateral * vLateral;
		}
		motor = drive * 0.25f;
		resistance = rolling * 0.25f;
		float meanGrip = adhesion * 0.25f;
		lateral *= meanGrip;
		// Keep a small steering budget on ice. A zero limit disables the cap.
		limit *= MAX(0.05f, meanGrip);
		self.contactYaw = MAX(-maxYawRate, MIN(maxYawRate,
			(self.contactYaw + torque * dt / base) / (1.0f + (yawDamping + lateral) * dt)));
		if (fabsf(vForward) + fabsf(vLateral) < 0.1f) self.contactYaw = 0;
	} else {
		self.contactYaw = 0;
	}
	vForward += motor * dt;
	vForward -= vForward * MIN(1.0f, resistance * dt);
	vLateral -= vLateral * MIN(1.0f, lateral * dt);

	// With slip, cap the entire velocity once, preserving its direction.
	if (vForward > maxSpeed && limit == 0.0f) {
		vForward = maxSpeed;
	} else if (vForward < -maxSpeed * 0.4f) {
		vForward = -maxSpeed * 0.4f;
	}

	// Bicycle model: the signed distance traveled this step determines
	// the heading change. A fixed steering angle gives a fixed radius.
	if (base > 0.0f) {
		float input = MAX(-1.0f, MIN(1.0f, self.steering));
		double angle = input * self.maxSteeringAngle * M_PI / 180.0;
		if (limit > 0.0f) {
			double speed = hypot(vForward, vLateral);
			if (speed > maxSpeed && maxSpeed >= 0.0f) {
				vForward *= maxSpeed / speed;
				vLateral *= maxSpeed / speed;
				speed = maxSpeed;
			}
			double yaw = vForward * tan(angle) / base;
			double load = fabs(yaw) * speed / limit;
			double traction = TGCorneringTraction(load);
			if (traction < 1.0 || oldLateral != 0.0f) {
				yaw *= traction;

				// The tires transmit only part of the body's turn to the
				// velocity. Grip recovery shares the same acceleration budget.
				double recovery = oldLateral != 0.0f && oldForward * vForward > 0.0f
					? atan2(oldForward * vLateral - oldLateral * vForward,
							oldForward * vForward + oldLateral * vLateral) : 0.0;
				double bound = speed > 0.0 ? limit * dt / speed : 0.0;
				double turn = yaw * dt;
				// The unmet fraction adds slip, but at least half the turn
				// reaches the velocity so countersteering remains effective.
				double transmitted = turn / (1.0 + (1.0 - traction));
				double motion = fmax(-bound, fmin(bound, recovery + transmitted));
				double slip = turn + recovery - motion;
				double c = cos(slip), s = sin(slip);
				float forward = vForward;
				vForward = (float)(forward * c + vLateral * s);
				vLateral = (float)(vLateral * c - forward * s);
			}
			self.rotation += (float)(yaw * dt * 180.0 / M_PI);
		} else {
			self.rotation += (float)(vForward * dt * tan(angle) / base * 180.0 / M_PI);
		}
	}

	if (self.contactYaw != 0) {
		float twist = self.contactYaw * dt;
		self.rotation += (float)(twist * 180.0 / M_PI);
		// Body rotation must not instantly rotate the momentum.
		float c = (float) cosf(twist), s = (float) sinf(twist);
		float forward = vForward;
		vForward = forward * c + vLateral * s;
		vLateral = vLateral * c - forward * s;
	}

	NSArray<NSNumber *> *speeds = self.gearSpeeds;
	if (speeds) {
		[self updateGears:vForward speeds:speeds];
	}

	// Recompose along the (updated) heading
	rad = self.rotation * (float)M_PI / 180.0f;
	fwdX = sinf(rad);
	fwdY = -cosf(rad);
	rightX = -fwdY;
	rightY = fwdX;
	_driveX += fwdX * motor;
	_driveY += fwdY * motor;
	_driveTolerance += fabsf(motor);
	self.velocityX = fwdX * vForward + rightX * vLateral;
	self.velocityY = fwdY * vForward + rightY * vLateral;

	float threshold = (self.skidThreshold > 0.0f) ? self.skidThreshold : maxSpeed * 0.2f;
	self.drifting = fabsf(vLateral) > threshold;
	if (self.skidMarks) {
		[self emitSkidMarksFwdX:fwdX fwdY:fwdY rightX:rightX rightY:rightY
					   vLateral:vLateral threshold:threshold];
	}
}

/** Simulated tachometer. Use the car's forward speed, excluding sideways drift. */
- (void)updateGears:(float)speed speeds:(NSArray<NSNumber *> *)speeds
{
	NSInteger next = 0;
	float revs = 0.0f;
	if (speed >= 1.0f) {
		NSInteger count = (NSInteger)speeds.count;
		next = MAX(1, MIN(self.gear, count));
		while (next < count && speed >= speeds[next - 1].floatValue) {
			next++;
		}
		// Leave a gap between shifts so a small speed change can't flip gears.
		while (next > 1 && speed < 0.8f * speeds[next - 2].floatValue) {
			next--;
		}
		revs = speed / speeds[next - 1].floatValue;
	} else if (speed <= -1.0f) {
		next = -1;
		revs = -speed / (0.4f * speeds.lastObject.floatValue);
	}
	self.gear = next;
	self.engineRpm = (int)roundf(900.0f + (7500.0f - 900.0f) * MIN(1.0f, revs));
}

/** Appends one trail segment per rear tire while drifting. Render thread. */
- (void)emitSkidMarksFwdX:(float)fwdX fwdY:(float)fwdY
				   rightX:(float)rightX rightY:(float)rightY
				 vLateral:(float)vLateral threshold:(float)threshold
{
	TGScene *sc = self.scene;
	if ((!self.drifting && fabsf(vLateral) <= threshold) || sc == nil) {
		_skidActive = NO; // break the ribbon so no segment bridges the gap
		return;
	}
	float w = [self drawWidth] * fabsf(self.scaleX);
	float h = [self drawHeight] * fabsf(self.scaleY);
	float axleX = self.x - fwdX * h * 0.28f;
	float axleY = self.y - fwdY * h * 0.28f;
	float trackX = rightX * w * 0.3f; // half the rear track width
	float trackY = rightY * w * 0.3f;
	float intensity = MIN(1.0f, fabsf(vLateral) / (threshold * 3.0f));
	float alpha = 0.15f + 0.3f * intensity;
	float markHalf = MAX(1.5f, w * 0.07f);

	for (int i = 0; i < 2; i++) {
		float side = (i == 0) ? -1.0f : 1.0f;
		float tireX = axleX + side * trackX;
		float tireY = axleY + side * trackY;
		if (_skidActive) {
			[sc.skidTrail addFromX:_lastTireX[i] y:_lastTireY[i]
							   toX:tireX y:tireY
						 halfWidth:markHalf alpha:alpha];
		}
		_lastTireX[i] = tireX;
		_lastTireY[i] = tireY;
	}
	_skidActive = YES;
}

- (float)hitRadius
{
	float w = [self drawWidth] * fabsf(self.scaleX);
	float h = [self drawHeight] * fabsf(self.scaleY);
	// hitboxScaleX/Y are deliberately absent: a circle has no axes.
	return MIN(w, h) * 0.5f * self.hitboxScale;
}

- (void)hitCenter:(float *)out
{
	float w = [self drawWidth];
	float h = [self drawHeight];
	float lx = (w / 2.0f - self.anchorX * w) * self.scaleX;
	float ly = (h / 2.0f - self.anchorY * h) * self.scaleY;
	float rad = self.rotation * (float)M_PI / 180.0f;
	float cosr = cosf(rad);
	float sinr = sinf(rad);
	out[0] = self.x + lx * cosr - ly * sinr;
	out[1] = self.y + lx * sinr + ly * cosr;
}

/**
 * Oriented hitbox: out = {centerX, centerY, halfWidth, halfHeight,
 * rotationRadians}. Same rect computeAABB boxes — same scales, same
 * hitboxScale shrink around the anchor — but kept as a turned rectangle
 * instead of being re-boxed to the axes.
 */
- (void)hitBox:(float *)out
{
	float w = [self drawWidth];
	float h = [self drawHeight];
	float sx = self.scaleX * self.hitboxScale * self.hitboxScaleX;
	float sy = self.scaleY * self.hitboxScale * self.hitboxScaleY;
	float lcx = (w / 2.0f - self.anchorX * w) * sx;
	float lcy = (h / 2.0f - self.anchorY * h) * sy;
	float rad = self.rotation * (float)M_PI / 180.0f;
	float cos_ = cosf(rad);
	float sin_ = sinf(rad);
	out[0] = self.x + lcx * cos_ - lcy * sin_;
	out[1] = self.y + lcx * sin_ + lcy * cos_;
	out[2] = fabsf(w * sx) / 2.0f;
	out[3] = fabsf(h * sy) / 2.0f;
	out[4] = rad;
}

- (void)computeAABB:(float *)out
{
	float w = [self drawWidth];
	float h = [self drawHeight];
	float ax = self.anchorX * w;
	float ay = self.anchorY * h;
	float rad = self.rotation * (float)M_PI / 180.0f;
	float cosr = cosf(rad);
	float sinr = sinf(rad);
	float hitboxScale = self.hitboxScale;
	float sx = self.scaleX * hitboxScale * self.hitboxScaleX;
	float sy = self.scaleY * hitboxScale * self.hitboxScaleY;
	float x = self.x;
	float y = self.y;
	out[0] = out[1] = FLT_MAX;
	out[2] = out[3] = -FLT_MAX;
	for (int i = 0; i < 4; i++) {
		float lx = (((i & 1) == 0) ? -ax : w - ax) * sx;
		float ly = ((i < 2) ? -ay : h - ay) * sy;
		float wx = x + lx * cosr - ly * sinr;
		float wy = y + lx * sinr + ly * cosr;
		out[0] = MIN(out[0], wx);
		out[1] = MIN(out[1], wy);
		out[2] = MAX(out[2], wx);
		out[3] = MAX(out[3], wy);
	}
}

- (void)updateAnimation:(float)dt
{
	if (!atomic_load_explicit(&_animationActive, memory_order_acquire)) {
		return;
	}
	TGAnimation *finished = nil;
	@synchronized (self) {
		if (!_playing || _currentAnimation == nil) {
			atomic_store_explicit(&_animationActive, false, memory_order_release);
			return;
		}
		_animationTime += dt;
		TGAnimation *a = _currentAnimation;
		NSInteger frameIndex = (NSInteger)(_animationTime * a.fps);
		if ((NSUInteger)frameIndex >= a.frameCount) {
			if (a.loop) {
				frameIndex = frameIndex % (NSInteger)a.frameCount;
			} else {
				finished = a;
				// Chained follow-up (play:then:): start the next queued
				// animation instead of holding the end frame.
				TGAnimation *next = nil;
				while (_animationQueue.count > 0) {
					TGAnimation *candidate = _animations[_animationQueue[0]];
					[_animationQueue removeObjectAtIndex:0];
					if (candidate != nil && candidate.frameCount > 0) {
						next = candidate;
						break;
					}
				}
				if (next != nil) {
					_currentAnimation = next;
					_animationTime = 0.0f;
					self.frame = next.frames[0];
				} else {
					self.frame = a.frames[a.frameCount - 1];
					_playing = NO;
					atomic_store_explicit(&_animationActive, false, memory_order_release);
				}
			}
		}
		if (finished == nil) {
			self.frame = a.frames[frameIndex];
		}
	}
	if (finished != nil) {
		id<TGSpriteEventListener> listener = self.eventListener;
		if (listener != nil) {
			[listener spriteAnimationComplete:self animationName:finished.name];
		}
	}
}

- (void)updateTweens:(float)dt
{
	// Writers publish under the same lock. Idle sprites need no monitor.
	if (!atomic_load_explicit(&_tweensActive, memory_order_acquire)) return;
	// Ticked in place under the lock — copying the array here would
	// allocate every frame for every animating sprite (the Android twin
	// iterates its COW list without copying). Tween updates only write
	// sprite properties, never back into _tweens.
	NSUInteger finishedCount = 0;
	@synchronized (_tweens) {
		if (_tweens.count == 0) {
			return;
		}
		for (NSUInteger i = 0; i < _tweens.count; ) {
			if ([_tweens[i] update:self delta:dt]) {
				[_tweens removeObjectAtIndex:i];
				finishedCount++;
			} else {
				i++;
			}
		}
		if (_tweens.count == 0) {
			atomic_store_explicit(&_tweensActive, false, memory_order_release);
		}
	}
	if (finishedCount > 0) {
		id<TGSpriteEventListener> listener = self.eventListener;
		if (listener != nil) {
			for (NSUInteger i = 0; i < finishedCount; i++) {
				[listener spriteTweenComplete:self];
			}
		}
	}
}

- (float)effectiveOpacity
{
	return self.opacity * self.attachOpacity;
}

- (BOOL)hitTestX:(float)px y:(float)py
{
	TGScene *sc = self.scene;
	if (self.screenFixed && sc != nil) {
		return [self hitTestPointX:[sc worldToScreenX:px] y:[sc worldToScreenY:py]];
	}
	return [self hitTestPointX:px y:py];
}

- (BOOL)hitTestPointX:(float)px y:(float)py
{
	if (!self.visible || [self effectiveOpacity] <= 0.0f || !self.touchEnabled) {
		return NO;
	}
	// Match the part of camera travel omitted by parallax rendering.
	if (!self.screenFixed && self.scrollFactor != 1.0f) {
		TGScene *sc = self.scene;
		if (sc != nil) {
			px -= (1.0f - self.scrollFactor) * sc.cameraX;
			py -= (1.0f - self.scrollFactor) * sc.cameraY;
		}
	}
	float w = [self drawWidth];
	float h = [self drawHeight];
	if (w <= 0.0f || h <= 0.0f) {
		return NO;
	}
	float dx = px - self.x;
	float dy = py - self.y;
	float rad = -self.rotation * (float)M_PI / 180.0f;
	float cosr = cosf(rad);
	float sinr = sinf(rad);
	float rx = dx * cosr - dy * sinr;
	float ry = dx * sinr + dy * cosr;
	float scaleX = self.scaleX;
	float scaleY = self.scaleY;
	float sx = (scaleX != 0.0f) ? scaleX : 1e-6f;
	float sy = (scaleY != 0.0f) ? scaleY : 1e-6f;
	float lx = rx / sx + self.anchorX * w;
	float ly = ry / sy + self.anchorY * h;
	if (self.circleHitbox) {
		// ellipse in local space, so touch matches the round art
		float nx = lx / w - 0.5f;
		float ny = ly / h - 0.5f;
		return nx * nx + ny * ny <= 0.25f;
	}
	return lx >= 0.0f && lx <= w && ly >= 0.0f && ly <= h;
}

@end
