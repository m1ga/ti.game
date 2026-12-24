package ti.game.engine;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** One continuously sampled source and an independent, visual-only track.
 * All mutations are serialized by the owning Scene. Times in milliseconds. */
final class MotionTrack
{
	static final int LIMIT = 24000;
	private static final int STRIDE = 5, BYTES = 24, MAGIC = 0x324d4754; // TGM2
	// Base64 uses four characters per group of three bytes, including padding.
	static final int MAX_ENCODED_LENGTH = 4 * ((8 + LIMIT * BYTES + 2) / 3);
	// A split puts the next segment's first sample exactly on the line, where
	// rounding can make it cross again. Callers poll from their last crossing.
	private static final double MIN_CROSSING_GAP = 1.0; // ms after `since`
	final Sprite source;
	Sprite target;
	private final double[] live;
	private double[] replay;
	private int end, cursor, offset;
	private boolean overflow;
	private double origin;
	double now;

	MotionTrack(Sprite source, int capacity)
	{
		this.source = source;
		live = new double[capacity * STRIDE];
		sample();
	}

	private void sample()
	{
		if (end == live.length) {
			// Keep recent crossings even when this segment can no longer be saved.
			int drop = (end / STRIDE / 2) * STRIDE;
			System.arraycopy(live, drop, live, 0, end - drop);
			end -= drop;
			overflow = true;
		}
		live[end++] = now;
		live[end++] = source.x;
		live[end++] = source.y;
		live[end++] = source.rotation;
		live[end++] = source.zIndex;
	}

	static double angle(double a, double b, double t)
	{
		double turn = (b - a) % 360;
		if (turn > 180) turn -= 360;
		if (turn < -180) turn += 360;
		return a + turn * t;
	}

	boolean step(float dt)
	{
		now += dt * 1000.0;
		sample();
		if (target == null) return false;
		double time = now - origin;
		if (time > replay[replay.length - STRIDE]) {
			hide();
			return false;
		}
		while (cursor + STRIDE < replay.length && replay[cursor + STRIDE] <= time) cursor += STRIDE;
		int a = cursor, b = Math.min(cursor + STRIDE, replay.length - STRIDE);
		boolean changed = applyPose(target, replay, a, b, time, (int) replay[a+4] + offset);
		target.visible = true;
		return changed;
	}

	// Both buffers start each sample with time, x, y and rotation.
	static boolean applyPose(Sprite target, double[] samples, int a, int b, double time, int z)
	{
		double t = b == a ? 0 : (time - samples[a]) / (samples[b] - samples[a]);
		target.x = (float) (samples[a+1] + (samples[b+1] - samples[a+1]) * t);
		target.y = (float) (samples[a+2] + (samples[b+2] - samples[a+2]) * t);
		target.rotation = (float) angle(samples[a+3], samples[b+3], t);
		boolean changed = target.zIndex != z;
		if (changed) target.zIndex = z;
		return changed;
	}

	void hide()
	{
		if (target != null && target.scene == source.scene) target.visible = false;
		target = null;
		replay = null;
	}

	// Signed distances to a finite line. Reject reverse passes and extensions.
	double crossing(double x, double y, double dx, double dy, double radius, double since)
	{
		for (int b = end - STRIDE; b > 0 && live[b] >= since; b -= STRIDE) {
			int a = b - STRIDE;
			double p = (live[a+1] - x) * dx + (live[a+2] - y) * dy;
			double q = (live[b+1] - x) * dx + (live[b+2] - y) * dy;
			if (!(p < 0 && q >= 0)) continue;
			double t = -p / (q - p);
			double u = live[a+1] + (live[b+1] - live[a+1]) * t - x;
			double v = live[a+2] + (live[b+2] - live[a+2]) * t - y;
			double time = live[a] + (live[b] - live[a]) * t;
			if (radius > 0 && u*u + v*v <= radius*radius && time - since > MIN_CROSSING_GAP) return time;
		}
		return -1;
	}

	// A delayed rules callback must not lose the samples following the cut.
	double[] split(double time, boolean keep)
	{
		if (!(time > live[0] && time <= now)) return null;
		int b = STRIDE;
		while (live[b] < time) b += STRIDE;
		int a = b - STRIDE;
		double t = (time - live[a]) / (live[b] - live[a]);
		double[] boundary = { time, live[a+1] + (live[b+1] - live[a+1]) * t,
			live[a+2] + (live[b+2] - live[a+2]) * t, angle(live[a+3], live[b+3], t),
			live[t == 1 ? b+4 : a+4] };
		double[] sealed = null;
		if (keep && !overflow) {
			sealed = new double[b + STRIDE];
			System.arraycopy(live, 0, sealed, 0, b);
			System.arraycopy(boundary, 0, sealed, b, STRIDE);
			for (int i = 0; i < sealed.length; i += STRIDE) sealed[i] -= origin;
		}
		if (live[b] == time) b += STRIDE;
		System.arraycopy(live, b, live, STRIDE, end - b);
		System.arraycopy(boundary, 0, live, 0, STRIDE);
		end = STRIDE + end - b;
		origin = time;
		overflow = false;
		hide();
		return sealed;
	}

	void play(Sprite copy, int zOffset, double[] decoded)
	{
		hide();
		target = copy;
		offset = zOffset;
		replay = decoded;
		cursor = 0;
	}

	private static int checksum(byte[] bytes)
	{
		int h = 0x811c9dc5;
		for (int i = 8; i < bytes.length; i++) h = (h ^ (bytes[i] & 255)) * 0x01000193;
		return h;
	}

	static byte[] encode(double[] data)
	{
		if (data == null) return null;
		ByteBuffer out = ByteBuffer.allocate(8 + data.length / STRIDE * BYTES).order(ByteOrder.LITTLE_ENDIAN);
		out.putInt(MAGIC).putInt(0);
		for (int i = 0; i < data.length; i += STRIDE) {
			out.putDouble(data[i]).putFloat((float) data[i+1]).putFloat((float) data[i+2])
				.putFloat((float) data[i+3]).putInt((int) data[i+4]);
		}
		out.putInt(4, checksum(out.array()));
		return out.array();
	}

	static double[] decode(byte[] bytes, int duration)
	{
		if (bytes == null || bytes.length < 8 + BYTES * 2 || bytes.length > 8 + BYTES * LIMIT
				|| (bytes.length - 8) % BYTES != 0 || duration <= 0) return null;
		ByteBuffer in = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
		if (in.getInt() != MAGIC || in.getInt() != checksum(bytes)) return null;
		double[] data = new double[(bytes.length - 8) / BYTES * STRIDE];
		for (int i = 0; i < data.length; i += STRIDE) {
			data[i] = in.getDouble();
			data[i+1] = in.getFloat();
			data[i+2] = in.getFloat();
			data[i+3] = in.getFloat();
			data[i+4] = in.getInt();
			if (!(i == 0 ? data[i] == 0 : data[i] > data[i-STRIDE]) ||
					!Double.isFinite(data[i+1] + data[i+2] + data[i+3])) return null;
		}
		return Math.abs(data[data.length - STRIDE] - duration) <= 1 ? data : null;
	}
}
