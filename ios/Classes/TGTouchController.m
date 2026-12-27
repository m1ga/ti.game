#import "TGTouchController.h"
#import "TGDebugHud.h"
#import "TGRope.h"
#import "TGScene.h"
#import "TGSprite.h"
#import <TitaniumKit/TitaniumKit.h>
#import <math.h>

static const NSTimeInterval kDragEventInterval = 0.1; // ~10 Hz 'drag' events
static const NSTimeInterval kTapTimeout = 0.3;

/** One finger's interaction with one sprite (Gesture on Android). */
@interface TGGesture : NSObject
@property (nonatomic, strong) UITouch *touch;
@property (nonatomic, strong) TGSprite *sprite;
@property (nonatomic, assign) float downX;
@property (nonatomic, assign) float downY;
@property (nonatomic, assign) NSTimeInterval downTime;
@property (nonatomic, assign) float grabOffsetX;
@property (nonatomic, assign) float grabOffsetY;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) NSTimeInterval lastDragEventTime;
@end

@implementation TGGesture
@end

@implementation TGTouchController {
	TGScene *_scene;
	__weak TiProxy *_viewProxy; // game view proxy — receives view-level press/tap/release
	CGFloat _contentScale;
	float _touchSlop;

	NSMutableArray<UITouch *> *_activeTouches; // ordered by begin
	NSMutableArray<TGGesture *> *_gestures;    // one per sprite-holding touch

	// View-level (first finger) state for the view tap
	float _downX, _downY;
	NSTimeInterval _downTime;

	// Two-finger pinch/rotate state: set while a modifier finger is down
	TGSprite *_modifierTarget;
	BOOL _rotating;
	float _lastAngle;
	float _lastPinchDistance;
	// 'rotate'/'pinch' cross the bridge at the same ~10 Hz as 'drag'; the
	// pending flags make sure the final value still goes out on release
	NSTimeInterval _lastRotateEventTime;
	BOOL _rotatePending;
	NSTimeInterval _lastPinchEventTime;
	BOOL _pinchPending;

	// Set while the first finger landed on the debug HUD: that gesture
	// belongs to the HUD and reaches neither the sprites nor the view
	BOOL _hudCaptured;
}

- (instancetype)initWithScene:(TGScene *)scene
					viewProxy:(TiProxy *)viewProxy
				 contentScale:(CGFloat)contentScale
{
	if (self = [super init]) {
		_scene = scene;
		_viewProxy = viewProxy;
		_contentScale = contentScale;
		_touchSlop = 8.0f * (float)contentScale; // ~Android's scaled touch slop
		_activeTouches = [NSMutableArray array];
		_gestures = [NSMutableArray array];
	}
	return self;
}

- (void)updateContentScale:(CGFloat)contentScale
{
	_contentScale = MAX(0.01, contentScale);
	_touchSlop = 8.0f * (float)_contentScale;
}

// --- Geometry helpers ---------------------------------------------------

/** The touch slop is a screen-pixel distance, but gestures are tracked in
 *  world units, which shrink as the camera zooms in. Scaling the slop the
 *  same way keeps a tap a tap at every zoom level. */
- (float)worldSlop
{
	return _touchSlop / MAX(0.0001f, _scene.cameraScale);
}

/** screenFixed sprites already live in screen pixels. */
- (float)slopFor:(TGSprite *)s
{
	return s.screenFixed ? _touchSlop : [self worldSlop];
}

- (void)fireRotate:(TGSprite *)target
{
	fireOnSprite(target, @"rotate", @{ @"rotation": @(target.rotation) });
}

- (void)firePinch:(TGSprite *)s
{
	fireOnSprite(s, @"pinch", @{
		@"scaleX": @(s.scaleX),
		@"scaleY": @(s.scaleY)
	});
}

/** Touch in surface pixels — what the screen-space overlay is laid out in. */
- (CGPoint)surfacePoint:(UITouch *)touch inView:(UIView *)view
{
	CGPoint p = [touch locationInView:view];
	return CGPointMake(p.x * _contentScale, p.y * _contentScale);
}

/** Touch in world space: surface pixels mapped through camera + zoom. */
- (CGPoint)worldPointForSurface:(CGPoint)p
{
	return CGPointMake([_scene screenToWorldX:(float)p.x],
					   [_scene screenToWorldY:(float)p.y]);
}

/** Gestures track coordinates in the sprite's own space, so drags on
 *  screenFixed sprites (HUD buttons) follow the finger 1:1. */
- (CGPoint)pointForSprite:(TGSprite *)s surface:(CGPoint)surface world:(CGPoint)world
{
	if (s.screenFixed) {
		return surface;
	}
	float scroll = s.scrollFactor;
	if (scroll != 1.0f) {
		world.x -= (1.0f - scroll) * _scene.cameraX;
		world.y -= (1.0f - scroll) * _scene.cameraY;
	}
	return world;
}

static float distanceBetween(float x0, float y0, float x1, float y1)
{
	float dx = x1 - x0;
	float dy = y1 - y0;
	return sqrtf(dx * dx + dy * dy);
}

- (float)angleBetweenFirstTwoTouches:(UIView *)view
{
	CGPoint a = [_activeTouches[0] locationInView:view];
	CGPoint b = [_activeTouches[1] locationInView:view];
	return (float)(atan2(b.y - a.y, b.x - a.x) * 180.0 / M_PI);
}

- (float)distanceBetweenFirstTwoTouches:(UIView *)view
{
	CGPoint a = [_activeTouches[0] locationInView:view];
	CGPoint b = [_activeTouches[1] locationInView:view];
	return distanceBetween((float)a.x, (float)a.y, (float)b.x, (float)b.y);
}

// --- Gesture bookkeeping ------------------------------------------------

- (TGGesture *)gestureForTouch:(UITouch *)touch
{
	for (TGGesture *g in _gestures) {
		if (g.touch == touch) {
			return g;
		}
	}
	return nil;
}

- (TGGesture *)gestureForSprite:(TGSprite *)sprite
{
	for (TGGesture *g in _gestures) {
		if (g.sprite == sprite) {
			return g;
		}
	}
	return nil;
}

/** The sprite held by the earliest still-active finger, if any. */
- (TGSprite *)heldSprite
{
	return _gestures.firstObject.sprite;
}

// --- Event firing -------------------------------------------------------

- (NSMutableDictionary *)positionData:(TGSprite *)s
{
	return [NSMutableDictionary dictionaryWithDictionary:@{
		@"x": @(s.x),
		@"y": @(s.y)
	}];
}

/** View-level input: fires on the game view for every touch, whether or
 *  not it hit a sprite — e.g. tap-anywhere controls. */
- (void)fireOnView:(NSString *)event x:(float)x y:(float)y
{
	TiProxy *proxy = _viewProxy;
	if (proxy != nil && [proxy _hasListeners:event]) {
		[proxy fireEvent:event withObject:@{ @"x": @(x), @"y": @(y) }];
	}
}

static void fireOnSprite(TGSprite *sprite, NSString *event, NSDictionary *data)
{
	TiProxy *proxy = sprite.proxy;
	if (proxy != nil && [proxy _hasListeners:event]) {
		[proxy fireEvent:event withObject:data];
	}
}

// --- Touch handling -----------------------------------------------------

- (void)touchesBegan:(NSSet<UITouch *> *)touches inView:(UIView *)view
{
	for (UITouch *touch in touches) {
		[_activeTouches addObject:touch];
		CGPoint surface = [self surfacePoint:touch inView:view];
		CGPoint p = [self worldPointForSurface:surface];
		float wx = (float)p.x;
		float wy = (float)p.y;

		if (_activeTouches.count == 1) {
			// ACTION_DOWN — world space: hit-testing and drags track the camera
			[self resetAll];
			// The debug HUD is pinned to the surface, so it is tested in
			// surface pixels — before anything maps them into world space.
			// With the HUD off hitTest returns on an atomic read and the
			// game never notices this branch exists.
			_hudCaptured = [_scene.hud hitTestX:(float)surface.x y:(float)surface.y];
			if (_hudCaptured) {
				[_scene.hud toggleExpanded];
				continue;
			}
			_downX = wx;
			_downY = wy;
			_downTime = touch.timestamp;
			[self pointerDown:touch surface:surface world:p];
			[self fireOnView:@"press" x:wx y:wy];
		} else {
			// ACTION_POINTER_DOWN
			BOOL claimed = [self pointerDown:touch surface:surface world:p];
			if (!claimed && _activeTouches.count == 2) {
				// second finger on empty space (or the held sprite
				// itself) modifies the held sprite: pinch / rotate
				_modifierTarget = [self heldSprite];
				if (_modifierTarget != nil && _modifierTarget.rotatable) {
					_rotating = YES;
					_lastAngle = [self angleBetweenFirstTwoTouches:view];
				}
				_lastPinchDistance = [self distanceBetweenFirstTwoTouches:view];
			}
		}
	}
}

/** Hit-tests a new finger and claims the sprite (a new TGGesture) if no
 *  other finger holds it yet. Returns whether a sprite was claimed. */
- (BOOL)pointerDown:(UITouch *)touch surface:(CGPoint)surface world:(CGPoint)world
{
	TGSprite *hit = [_scene hitTestX:(float)world.x y:(float)world.y surface:surface];
	if (hit == nil || [self gestureForSprite:hit] != nil) {
		return NO;
	}
	CGPoint point = [self pointForSprite:hit surface:surface world:world];
	float tx = (float)point.x, ty = (float)point.y;
	TGGesture *g = [TGGesture new];
	g.touch = touch;
	g.sprite = hit;
	g.downX = tx;
	g.downY = ty;
	g.downTime = touch.timestamp;
	g.grabOffsetX = tx - hit.x;
	g.grabOffsetY = ty - hit.y;
	[_gestures addObject:g];
	NSMutableDictionary *data = [self positionData:hit];
	data[@"touchX"] = @(tx);
	data[@"touchY"] = @(ty);
	fireOnSprite(hit, @"press", data);
	return YES;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches inView:(UIView *)view
{
	TGSprite *target = _modifierTarget;

	if (_activeTouches.count >= 2 && target != nil) {
		NSTimeInterval now = [touches anyObject].timestamp;
		if (_rotating) {
			float angle = [self angleBetweenFirstTwoTouches:view];
			// atan2 flips from +180 to -180 between the fingers' two
			// positions: the delta must take the short way round or one
			// move adds a whole turn to the rotation
			float delta = angle - _lastAngle;
			if (delta > 180.0f) {
				delta -= 360.0f;
			} else if (delta < -180.0f) {
				delta += 360.0f;
			}
			target.rotation += delta;
			_lastAngle = angle;
			if (now - _lastRotateEventTime >= kDragEventInterval) {
				_lastRotateEventTime = now;
				_rotatePending = NO;
				[self fireRotate:target];
			} else {
				_rotatePending = YES;
			}
		}
		// Pinch-to-scale (the ScaleGestureDetector equivalent): incremental
		// factor from the change in finger distance
		if (target.pinchable) {
			float dist = [self distanceBetweenFirstTwoTouches:view];
			if (_lastPinchDistance > 0.0f && dist > 0.0f) {
				float factor = dist / _lastPinchDistance;
				target.scaleX *= factor;
				target.scaleY *= factor;
				if (now - _lastPinchEventTime >= kDragEventInterval) {
					_lastPinchEventTime = now;
					_pinchPending = NO;
					[self firePinch:target];
				} else {
					_pinchPending = YES;
				}
			}
			_lastPinchDistance = dist;
		}
	}

	for (UITouch *touch in touches) {
		TGGesture *g = [self gestureForTouch:touch];
		if (g == nil || !g.sprite.draggable) {
			continue;
		}
		if (g.sprite == target) {
			continue; // two-finger gesture owns this sprite
		}
		CGPoint surface = [self surfacePoint:touch inView:view];
		CGPoint p = g.sprite.screenFixed ? surface :
			[self pointForSprite:g.sprite surface:surface world:[self worldPointForSurface:surface]];
		[self drag:g toX:(float)p.x y:(float)p.y time:touch.timestamp];
	}
}

- (void)drag:(TGGesture *)g toX:(float)tx y:(float)ty time:(NSTimeInterval)now
{
	TGSprite *s = g.sprite;
	if (!g.dragging && distanceBetween(tx, ty, g.downX, g.downY) > [self slopFor:s]) {
		g.dragging = YES;
		s.dragged = YES;
		[s clearPositionTweens];
		fireOnSprite(s, @"dragstart", [self positionData:s]);
	}
	if (!g.dragging) {
		return;
	}
	float nx = tx - g.grabOffsetX;
	float ny = ty - g.grabOffsetY;
	// Clamp against any rope tethering this sprite here at the
	// source — the rope's own per-frame clamp would only pull it
	// back a frame later, which renders as a visible jump past the
	// rope end. The anchor is the fixed x/y, or the sprite at the
	// other end when a finger owns that one too (multi-touch: both
	// ends held, neither yields — see TGRope update). A free other
	// end is skipped: the rope tows it behind the drag instead.
	for (TGRope *r in [_scene ropesSnapshot]) {
		if (r.maxLength <= 0.0f) {
			continue;
		}
		float ax, ay;
		if (r.tail == s && r.head == nil) {
			ax = r.x;
			ay = r.y;
		} else if (r.tail == s && r.head != nil && r.head.dragged) {
			ax = r.head.x;
			ay = r.head.y;
		} else if (r.head == s && r.tail != nil && r.tail.dragged) {
			ax = r.tail.x;
			ay = r.tail.y;
		} else {
			continue;
		}
		float dx = nx - ax;
		float dy = ny - ay;
		float d = sqrtf(dx * dx + dy * dy);
		if (d > r.maxLength && d > 1e-5f) {
			nx = ax + dx / d * r.maxLength;
			ny = ay + dy / d * r.maxLength;
		}
	}
	s.x = nx;
	s.y = ny;
	// The finger owns the sprite: keep physics from
	// accumulating velocity underneath the drag.
	s.velocityX = 0.0f;
	s.velocityY = 0.0f;
	if (now - g.lastDragEventTime >= kDragEventInterval) {
		g.lastDragEventTime = now;
		fireOnSprite(s, @"drag", [self positionData:s]);
	}
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches inView:(UIView *)view
{
	for (UITouch *touch in touches) {
		CGPoint surface = [self surfacePoint:touch inView:view];
		CGPoint p = [self worldPointForSurface:surface];
		float upX = (float)p.x;
		float upY = (float)p.y;
		[_activeTouches removeObjectIdenticalTo:touch];

		if (_activeTouches.count > 0) {
			// ACTION_POINTER_UP
			[self finishGestureForTouch:touch surface:surface world:p allowTap:YES];
			if (_activeTouches.count < 2) {
				// the last throttled values are the ones that stick
				if (_rotatePending && _modifierTarget != nil) {
					[self fireRotate:_modifierTarget];
				}
				if (_pinchPending && _modifierTarget != nil) {
					[self firePinch:_modifierTarget];
				}
				_rotatePending = NO;
				_pinchPending = NO;
				_rotating = NO;
				_modifierTarget = nil;
				_lastPinchDistance = 0.0f;
			}
			continue;
		}

		// ACTION_UP — last finger left the screen
		if (_hudCaptured) {
			_hudCaptured = NO;
			[self resetAll];
			continue;
		}
		if (touch.timestamp - _downTime < kTapTimeout
				&& distanceBetween(upX, upY, _downX, _downY) <= [self worldSlop]) {
			[self fireOnView:@"tap" x:upX y:upY];
		}
		[self fireOnView:@"release" x:upX y:upY];
		[self finishGestureForTouch:touch surface:surface world:p allowTap:YES];
		[self resetAll];
	}
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches inView:(UIView *)view
{
	for (UITouch *touch in touches) {
		[_activeTouches removeObjectIdenticalTo:touch];
	}
	if (_hudCaptured && _activeTouches.count == 0) {
		_hudCaptured = NO;
		[self resetAll];
		return;
	}
	if (_activeTouches.count == 0) {
		// ACTION_CANCEL
		UITouch *touch = touches.anyObject;
		CGPoint p = [self worldPointForSurface:[self surfacePoint:touch inView:view]];
		[self fireOnView:@"release" x:(float)p.x y:(float)p.y];
	}
	for (UITouch *touch in touches) {
		[self finishGestureForTouch:touch surface:CGPointZero world:CGPointZero allowTap:NO];
	}
	if (_activeTouches.count == 0) {
		[self resetAll];
	} else if (_activeTouches.count < 2) {
		_rotating = NO;
		_modifierTarget = nil;
		_lastPinchDistance = 0.0f;
	}
}

- (void)finishGestureForTouch:(UITouch *)touch
					  surface:(CGPoint)surface
						world:(CGPoint)world
					 allowTap:(BOOL)allowTap
{
	TGGesture *g = [self gestureForTouch:touch];
	if (g == nil) {
		return;
	}
	[_gestures removeObjectIdenticalTo:g];
	TGSprite *s = g.sprite;
	s.dragged = NO;
	if (g.dragging) {
		fireOnSprite(s, @"dragend", [self positionData:s]);
	} else if (allowTap && touch.timestamp - g.downTime < kTapTimeout) {
		CGPoint point = [self pointForSprite:s surface:surface world:world];
		if (distanceBetween((float)point.x, (float)point.y, g.downX, g.downY) <= [self slopFor:s]) {
			NSMutableDictionary *data = [self positionData:s];
			data[@"touchX"] = @((float)point.x);
			data[@"touchY"] = @((float)point.y);
			fireOnSprite(s, @"tap", data);
		}
	}
	fireOnSprite(s, @"release", [self positionData:s]);
}

- (void)resetAll
{
	for (TGGesture *g in _gestures) {
		g.sprite.dragged = NO;
	}
	[_gestures removeAllObjects];
	_modifierTarget = nil;
	_rotating = NO;
	_lastPinchDistance = 0.0f;
	_hudCaptured = NO;
}

@end
