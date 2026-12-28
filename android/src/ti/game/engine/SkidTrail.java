package ti.game.engine;

/**
 * Ring buffer of fading skid-mark segments, emitted by carMode sprites with
 * skidMarks enabled. Appended, aged and drawn on the GL thread only — no
 * synchronization needed. When full, the oldest segments are overwritten;
 * faded-out segments drop off the tail, so memory stays bounded and old
 * marks fade away instead of accumulating forever.
 */
public class SkidTrail
{
	private static final int MAX_SEGMENTS = 1500;
	private static final int FLOATS = 5; // x0, y0, x1, y1, halfWidth
	private static final float FADE_PER_SECOND = 0.03f;
	private static final float MIN_ALPHA = 0.02f;

	private final float[] segments = new float[MAX_SEGMENTS * FLOATS];
	// All strokes fade at the same rate. Advance one clock instead of
	// rewriting up to 1500 opacities per step, even when offscreen.
	private final double[] initialAlpha = new double[MAX_SEGMENTS];
	private double fade;
	private int head = 0;  // next write slot
	private int count = 0;

	public void add(float x0, float y0, float x1, float y1, float halfWidth, float alpha)
	{
		int i = head * FLOATS;
		segments[i] = x0;
		segments[i + 1] = y0;
		segments[i + 2] = x1;
		segments[i + 3] = y1;
		segments[i + 4] = halfWidth;
		initialAlpha[head] = fade + alpha;
		head = (head + 1) % MAX_SEGMENTS;
		if (count < MAX_SEGMENTS) {
			count++;
		}
	}

	public boolean isEmpty()
	{
		return count == 0;
	}

	/** Ages all segments and drops fully faded ones from the tail. */
	public void update(float dt)
	{
		if (count == 0) return;
		fade += FADE_PER_SECOND * dt;
		while (count > 0) {
			int slot = (head - count + MAX_SEGMENTS) % MAX_SEGMENTS;
			if (initialAlpha[slot] - fade > MIN_ALPHA) {
				break;
			}
			count--;
		}
	}

	public void draw(SpriteBatch batch, int whiteTexture, float left, float top, float right, float bottom)
	{
		int slot = (head - count + MAX_SEGMENTS) % MAX_SEGMENTS;
		for (int k = 0; k < count; k++, slot++) {
			if (slot == MAX_SEGMENTS) slot = 0;
			int i = slot * FLOATS;
			float x0 = segments[i], y0 = segments[i + 1], x1 = segments[i + 2], y1 = segments[i + 3];
			float half = segments[i + 4];
			// Cull only for this camera. A line can cross the view with both
			// endpoints outside, and either edge can extend past its center.
			if ((x0 < left - half && x1 < left - half)
				|| (x0 > right + half && x1 > right + half)
				|| (y0 < top - half && y1 < top - half)
				|| (y0 > bottom + half && y1 > bottom + half)) continue;
			float alpha = (float) (initialAlpha[slot] - fade);
			if (alpha > 0f) {
				batch.drawLine(whiteTexture, x0, y0, x1, y1, half, 0.07f, 0.07f, 0.08f, alpha);
			}
		}
	}

	public void clear()
	{
		fade = 0;
		head = 0;
		count = 0;
	}
}
