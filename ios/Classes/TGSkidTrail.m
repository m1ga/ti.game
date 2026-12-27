#import "TGSkidTrail.h"
#import "TGSpriteBatch.h"

enum { kMaxSegments = 1500, kFloats = 5 }; // x0, y0, x1, y1, halfWidth
static const float kFadePerSecond = 0.03f;
static const float kMinAlpha = 0.02f;

@implementation TGSkidTrail {
	float _segments[kMaxSegments * kFloats];
	// All strokes use the same fade clock, including those outside the view.
	double _initialAlpha[kMaxSegments];
	double _fade;
	int _head;  // next write slot
	int _count;
}

- (void)addFromX:(float)x0 y:(float)y0 toX:(float)x1 y:(float)y1
	   halfWidth:(float)halfWidth alpha:(float)alpha
{
	int i = _head * kFloats;
	_segments[i] = x0;
	_segments[i + 1] = y0;
	_segments[i + 2] = x1;
	_segments[i + 3] = y1;
	_segments[i + 4] = halfWidth;
	_initialAlpha[_head] = _fade + alpha;
	_head = (_head + 1) % kMaxSegments;
	if (_count < kMaxSegments) {
		_count++;
	}
}

- (BOOL)isEmpty
{
	return _count == 0;
}

- (void)update:(float)dt
{
	if (_count == 0) return;
	_fade += kFadePerSecond * dt;
	while (_count > 0) {
		int slot = (_head - _count + kMaxSegments) % kMaxSegments;
		if (_initialAlpha[slot] - _fade > kMinAlpha) {
			break;
		}
		_count--;
	}
}

- (void)draw:(TGSpriteBatch *)batch whiteTexture:(TGMetalTexture *)whiteTexture
	viewLeft:(float)left viewTop:(float)top viewRight:(float)right viewBottom:(float)bottom
{
	int slot = (_head - _count + kMaxSegments) % kMaxSegments;
	for (int k = 0; k < _count; k++, slot++) {
		if (slot == kMaxSegments) slot = 0;
		int i = slot * kFloats;
		float x0 = _segments[i], y0 = _segments[i + 1], x1 = _segments[i + 2], y1 = _segments[i + 3];
		float half = _segments[i + 4];
		// Test the whole stroke against this pane without removing it from the ring.
		if ((x0 < left - half && x1 < left - half)
			|| (x0 > right + half && x1 > right + half)
			|| (y0 < top - half && y1 < top - half)
			|| (y0 > bottom + half && y1 > bottom + half)) continue;
		float alpha = (float)(_initialAlpha[slot] - _fade);
		if (alpha > 0.0f) {
			[batch drawLine:whiteTexture fromX:x0 y:y0 toX:x1 y:y1
				halfThickness:half r:0.07f g:0.07f b:0.08f a:alpha];
		}
	}
}

- (void)clear
{
	_fade = 0;
	_head = 0;
	_count = 0;
}

@end
