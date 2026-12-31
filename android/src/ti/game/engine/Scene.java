package ti.game.engine;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.Iterator;
import java.util.List;
import java.util.Set;

/**
 * The native scene graph: an ordered list of sprites plus background color.
 * Shared between the JS thread (add/remove/property writes), the UI thread
 * (touch hit-testing) and the GL thread (update + draw), so all list access
 * goes through `lock`.
 */
public class Scene
{
	public final Object lock = new Object();

	private final List<Sprite> sprites = new ArrayList<>();
	private final List<ParticleEmitter> emitters = new ArrayList<>();
	private final List<Rope> ropes = new ArrayList<>();
	private final List<TileLayer> tileLayers = new ArrayList<>();
	private volatile boolean zOrderDirty = false;
	// Cached draw-order copies, replaced (never mutated) whenever the order
	// changes — the GL thread, touch thread and JS queries share them, so a
	// caller must treat the returned lists as read-only.
	private List<Sprite> ordered = new ArrayList<>();
	private List<ParticleEmitter> orderedEmitters = new ArrayList<>();
	private List<Rope> orderedRopes = new ArrayList<>();
	private List<TileLayer> orderedLayers = new ArrayList<>();
	private boolean emittersDirty = true;
	private boolean ropesDirty = true;
	private boolean layersDirty = true;
	// Per-frame scratch (GL thread only): the sprites that can take part in
	// a collision at all, so movers don't rescan every decorative sprite
	private final List<Sprite> tagged = new ArrayList<>();
	// Grid index over `tagged`, rebuilt twice per frame (see Broadphase)
	private final Broadphase broadphase = new Broadphase();
	private double physicsTime = 0d;
	private volatile MotionCapture motion;

	// Render-thread writes only, after physics. Seal the first pass on the
	// exact frame on which the second starts. No per-frame bridge traffic.
	private static final class MotionCapture
	{
		final Sprite source;
		Sprite target;
		final double[] points, comparison;
		static final int STRIDE = 9, OBSERVED = 14;
		int count, observed, cursor, zOffset;
		double origin, playback;
		boolean overflow;

		MotionCapture(Sprite sprite, int capacity)
		{
			source = sprite;
			points = new double[capacity * STRIDE];
			comparison = new double[capacity * OBSERVED];
		}

		void sample(double[] output, int i, double time)
		{
			output[i] = time;
			output[i + 1] = source.x;
			output[i + 2] = source.y;
			output[i + 3] = source.rotation;
			output[i + 4] = source.velocityX;
			output[i + 5] = source.velocityY;
			output[i + 6] = source.steering;
			output[i + 7] = source.throttle;
			output[i + 8] = source.zIndex;
		}

		boolean step(double now)
		{
			if (overflow) return false;
			if (count == 0) origin = now;
			if (observed == 0) {
				if (count == points.length) {
					overflow = true;
					return false;
				}
				sample(points, count, now - origin);
				count += STRIDE;
				if (target == null) return false;
				playback = now;
			}
			if (observed == comparison.length) {
				overflow = true;
				target.visible = false;
				return false;
			}
			double elapsed = now - playback;
			boolean shown = elapsed <= points[count - STRIDE], reordered = false;
			if (shown) {
				while (cursor + STRIDE < count && points[cursor + STRIDE] <= elapsed) cursor += STRIDE;
				int a = cursor, b = Math.min(a + STRIDE, count - STRIDE);
				reordered = MotionTrack.applyPose(target, points, a, b, elapsed, (int) points[a + 8] + zOffset);
			}
			target.visible = shown;
			sample(comparison, observed, elapsed);
			comparison[observed + 9] = target.x;
			comparison[observed + 10] = target.y;
			comparison[observed + 11] = target.rotation;
			comparison[observed + 12] = target.zIndex;
			comparison[observed + 13] = shown ? 1 : 0;
			observed += OBSERVED;
			return reordered;
		}

		String trace()
		{
			StringBuilder out = new StringBuilder("pass,ms,x,y,degrees,vx,vy,steering,throttle,z,copyX,copyY,copyDegrees,copyZ\n");
			for (int pass = 1; pass <= 2; pass++) {
				double[] data = pass == 1 ? points : comparison;
				int end = pass == 1 ? count : observed;
				for (int i = 0; i < end; i += pass == 1 ? STRIDE : OBSERVED) {
					out.append(pass).append(',').append(data[i] * 1000);
					for (int k = 1; k <= 7; k++) out.append(',').append((float) data[i + k]);
					out.append(',').append((int) data[i + 8]);
					if (pass == 2 && data[i + 13] != 0) {
						for (int k = 9; k <= 11; k++) out.append(',').append((float) data[i + k]);
						out.append(',').append((int) data[i + 12]);
					} else {
						out.append(",,,,");
					}
					out.append('\n');
				}
			}
			return out.toString();
		}
	}

	private volatile MotionTrack track;

	public static final int MAX_MOTION_DATA_LENGTH = MotionTrack.MAX_ENCODED_LENGTH;

	private boolean canReplay(Sprite source, Sprite target)
	{
		return target != null && target != source && target.scene == this && !target.carMode
			&& target.collisionGroup == null && target.attachTarget == null;
	}

	public boolean beginMotionTrack(Sprite source, int capacity)
	{
		synchronized (lock) {
			if (track != null || motion != null || source == null || source.scene != this ||
					capacity < 2 || capacity > MotionTrack.LIMIT) return false;
			track = new MotionTrack(source, capacity);
			return true;
		}
	}

	public double motionTrackTime()
	{
		synchronized (lock) {
			return track == null ? -1 : track.now;
		}
	}

	public double motionCrossing(double x, double y, double dx, double dy, double radius, double since)
	{
		synchronized (lock) {
			return track == null ? -1 : track.crossing(x, y, dx, dy, radius, since);
		}
	}

	public byte[] splitMotionTrack(double time, boolean keep)
	{
		double[] sealed;
		synchronized (lock) {
			if (track == null) return null;
			sealed = track.split(time, keep);
		}
		return MotionTrack.encode(sealed);
	}

	public boolean playMotionTrack(Sprite target, int offset, byte[] data, int duration)
	{
		double[] decoded = MotionTrack.decode(data, duration);
		synchronized (lock) {
			if (track == null || decoded == null || !canReplay(track.source, target)) return false;
			track.play(target, offset, decoded);
			return true;
		}
	}

	public void endMotionTrack()
	{
		synchronized (lock) {
			if (track != null) track.hide();
			track = null;
		}
	}

	public boolean startMotionCapture(Sprite source, int capacity)
	{
		if (source == null || source.scene != this || capacity < 2 || capacity > MotionTrack.LIMIT) return false;
		MotionCapture take = new MotionCapture(source, capacity);
		synchronized (lock) {
			if (motion != null || track != null || source.scene != this) return false;
			motion = take;
			return true;
		}
	}

	public boolean playMotionCapture(Sprite target, int zOffset)
	{
		synchronized (lock) {
			MotionCapture take = motion;
			if (take == null || take.target != null || take.count == 0 || take.count == take.points.length || take.overflow ||
				!canReplay(take.source, target)) return false;
			take.zOffset = zOffset;
			take.target = target;
			return true;
		}
	}

	public String endMotionCapture(boolean exportTrace)
	{
		MotionCapture take;
		synchronized (lock) {
			take = motion;
			if (take == null) return null;
			motion = null;
			if (take.target != null && take.target.scene == this) take.target.visible = false;
		}
		return exportTrace && !take.overflow ? take.trace() : null;
	}

	/** Renders debug overlays for every sprite (GameView.debug = { hitbox: true }). */
	public volatile boolean debugAll = false;

	/** On-screen performance HUD (GameView.debug = { hud: 'topRight' }).
	 *  Lives here because three threads reach it: the JS thread configures
	 *  it, the GL thread lays it out, the UI thread hit-tests it. */
	public final DebugHud hud = new DebugHud();

	/** Render telemetry behind the HUD and the 'performance' event. Off
	 *  until one of the two asks for it; see FrameStats. */
	public final FrameStats stats = new FrameStats();

	/** Fading skid-mark segments emitted by carMode sprites (skidMarks).
	 *  Drawn above sprites with zIndex <= 0 and below everything else. */
	public final SkidTrail skidTrail = new SkidTrail();

	// Surface size in pixels, kept current by the renderer — the world
	// bounds used for wrapAround sprites.
	public volatile float worldWidth = 0f;
	public volatile float worldHeight = 0f;

	// Optional circular logical world. Only sprites with wrapWorldX opt in;
	// screenFixed sprites are always excluded. The camera stays continuous
	// so following a sprite across the seam never jumps.
	public volatile boolean worldWrapXEnabled = false;
	public volatile float worldWrapMinX = 0f;
	public volatile float worldWrapMaxX = 0f;

	// Camera: world-space offset of the view's top-left corner (at scale
	// 1). The renderer shifts the projection by it and the touch
	// controller maps screen touches back into world space.
	public volatile float cameraX = 0f;
	public volatile float cameraY = 0f;

	// Zoom, anchored on the view center: the visible region shrinks to
	// surface/cameraScale around the center of the scale-1 view rect.
	public volatile float cameraScale = 1f;

	// Global time multiplier: 1 = normal, 0.5 = slow motion, 0 = frozen.
	// Scales the dt fed to sprites, emitters, ropes, camera and shake —
	// rendering and touch input keep running, so 0 works as a pause that
	// still draws (menus, hit-stop juice).
	public volatile float timeScale = 1f;

	// Native dead-zone follow. Vertical is always active while a target is
	// set (topFraction/bottomFraction of the visible height); horizontal
	// only when followLeftFraction >= 0. cameraMaxY = legacy vertical
	// clamp (0 = never below the start). followSmoothing 0 = snap, else
	// the fraction of the remaining distance covered per 1/60 s.
	public volatile Sprite followTarget;
	public volatile float followTopFraction = 0.33f;
	public volatile float followBottomFraction = 0.7f;
	public volatile float followLeftFraction = -1f;
	public volatile float followRightFraction = 0.65f;
	public volatile float followSmoothing = 0f;
	public volatile float cameraMaxY = 0f;

	// Follow look-ahead: the camera leads the target by up to this many px
	// in the direction it is moving (0 = off, per axis), so the player sees
	// where they are going instead of where they have been. The lead eases
	// in and out by followLookAheadSmoothing — the fraction of the
	// remaining lead covered per 1/60 s, 0 = snap — and reads the target's
	// per-frame movement, so tweens, paths and drags count as much as
	// velocity. Below LOOK_AHEAD_MIN_SPEED the target counts as standing
	// still and the lead eases back to zero.
	public volatile float followLookAheadX = 0f;
	public volatile float followLookAheadY = 0f;
	public volatile float followLookAheadSmoothing = 0.08f;
	private static final float LOOK_AHEAD_MIN_SPEED = 10f; // px/s
	private float leadX, leadY;      // GL thread
	private Sprite lastFollowTarget; // GL thread

	// Native camera zoom: requested from any thread, animated on the GL
	// thread on the game clock. A direct cameraScale write cancels it.
	private volatile boolean zoomRequested = false;
	private volatile boolean zoomCancelRequested = false;
	private volatile float zoomRequestScale = 1f;
	private volatile float zoomRequestDuration = 0f;
	private volatile String zoomRequestEasing = Easing.EASE_IN_OUT;
	private boolean zoomActive; // GL thread, as are the rest
	private float zoomFromScale, zoomToScale, zoomLength;
	private double zoomElapsed;
	private String zoomCurve;

	/** Receives discrete camera milestones on the GL thread. */
	public interface CameraListener {
		void onZoomComplete(float scale);
	}

	public volatile CameraListener cameraListener;

	/** Eases cameraScale to `scale` over `duration` seconds (0 = next frame). */
	public void zoomTo(float scale, float duration, String easing)
	{
		zoomRequestScale = scale;
		zoomRequestDuration = duration;
		zoomRequestEasing = easing;
		zoomCancelRequested = false;
		zoomRequested = true;
	}

	/** Drops a running or pending zoomTo; cameraScale stays where it is. */
	public void cancelZoom()
	{
		zoomRequested = false;
		zoomCancelRequested = true;
	}

	// Camera bounds: clamp the visible rect into this world rect.
	public volatile boolean cameraBoundsEnabled = false;
	public volatile float boundsMinX, boundsMinY, boundsMaxX, boundsMaxY;

	// Camera shake, requested from any thread, animated on the GL thread.
	private volatile float pendingShakeStrength = -1f;
	private volatile float pendingShakeDuration = 0f;
	private float shakeStrength, shakeDuration, shakeRemaining, shakeTime;
	public float shakeOffsetX, shakeOffsetY; // GL thread (renderer) only

	/** Kicks off (or restarts) a camera shake. strength px, duration s. */
	public void shake(float strength, float duration)
	{
		pendingShakeDuration = duration;
		pendingShakeStrength = strength;
	}

	// --- Game-clock timers ------------------------------------------------
	// Ticked with the timeScale-scaled dt, so they slow down with the scene
	// and freeze at timeScale 0 — unlike JS setTimeout. Added from the JS
	// thread, fired from the GL thread through the listener (discrete,
	// never per frame).

	/** Receives expired timer ids on the GL thread. */
	public interface TimerListener {
		void onTimer(int id, boolean repeats);
	}

	public volatile TimerListener timerListener;

	private static final class GameTimer
	{
		final int id;
		final float interval; // seconds, game time
		final boolean repeats;
		float remaining;

		GameTimer(int id, float interval, boolean repeats)
		{
			this.id = id;
			this.interval = interval;
			this.repeats = repeats;
			this.remaining = interval;
		}
	}

	private final List<GameTimer> timers = new ArrayList<>();
	private int nextTimerId = 1;

	/** Schedules a timer on the game clock; returns its cancel id. */
	public int addTimer(float seconds, boolean repeats)
	{
		synchronized (timers) {
			GameTimer timer = new GameTimer(nextTimerId++, Math.max(0.001f, seconds), repeats);
			timers.add(timer);
			return timer.id;
		}
	}

	public void cancelTimer(int id)
	{
		synchronized (timers) {
			for (Iterator<GameTimer> it = timers.iterator(); it.hasNext();) {
				if (it.next().id == id) {
					it.remove();
					return;
				}
			}
		}
	}

	/** Ticks timers with scaled dt; fires listeners outside the lock. */
	private void updateTimers(float dt)
	{
		if (dt <= 0f) {
			return; // frozen (timeScale 0) — game time stands still
		}
		List<GameTimer> fired = null;
		synchronized (timers) {
			for (Iterator<GameTimer> it = timers.iterator(); it.hasNext();) {
				GameTimer timer = it.next();
				timer.remaining -= dt;
				if (timer.remaining <= 0f) {
					if (fired == null) {
						fired = new ArrayList<>();
					}
					fired.add(timer);
					if (timer.repeats) {
						// at most one fire per frame; after a long stall,
						// restart the interval instead of bursting
						timer.remaining += timer.interval;
						if (timer.remaining < 0f) {
							timer.remaining = timer.interval;
						}
					} else {
						it.remove();
					}
				}
			}
		}
		TimerListener listener = timerListener;
		if (fired != null && listener != null) {
			for (GameTimer timer : fired) {
				listener.onTimer(timer.id, timer.repeats);
			}
		}
	}

	/** World x of the visible rect's left edge (accounts for zoom). */
	public float viewOriginX()
	{
		float s = Math.max(0.0001f, cameraScale);
		return cameraX + (worldWidth - worldWidth / s) / 2f;
	}

	public float viewOriginY()
	{
		float s = Math.max(0.0001f, cameraScale);
		return cameraY + (worldHeight - worldHeight / s) / 2f;
	}

	/** Maps a surface touch position into world space (camera + zoom). */
	public float screenToWorldX(float sx)
	{
		return viewOriginX() + sx / Math.max(0.0001f, cameraScale);
	}

	public float screenToWorldY(float sy)
	{
		return viewOriginY() + sy / Math.max(0.0001f, cameraScale);
	}

	public float worldWrapWidth()
	{
		return worldWrapXEnabled ? worldWrapMaxX - worldWrapMinX : 0f;
	}

	/** Canonical x in [minX, maxX). */
	public float normalizeWorldX(float x)
	{
		float width = worldWrapWidth();
		if (width <= 0f) {
			return x;
		}
		float normalized = (x - worldWrapMinX) % width;
		if (normalized < 0f) {
			normalized += width;
		}
		return worldWrapMinX + normalized;
	}

	/** Periodic image of x closest to reference. */
	public float nearestWorldX(float x, float reference)
	{
		float width = worldWrapWidth();
		if (width <= 0f) {
			return x;
		}
		return x + (float) Math.floor((reference - x) / width + 0.5f) * width;
	}

	/** Maps a world position back to surface coordinates (screenFixed sprites). */
	public float worldToScreenX(float wx)
	{
		return (wx - viewOriginX()) * Math.max(0.0001f, cameraScale);
	}

	public float worldToScreenY(float wy)
	{
		return (wy - viewOriginY()) * Math.max(0.0001f, cameraScale);
	}

	public volatile float bgRed = 0f;
	public volatile float bgGreen = 0f;
	public volatile float bgBlue = 0f;
	public volatile float bgAlpha = 1f;

	// Fullscreen camera effect (JS thread writes, GL thread reads): the
	// scene renders into an offscreen texture and PostEffect draws it to
	// the screen through the effect shader. NONE renders directly.
	public volatile int cameraEffect = PostEffect.NONE;
	public volatile float effectTintR = 1f;
	public volatile float effectTintG = 1f;
	public volatile float effectTintB = 1f;
	public volatile float effectIntensity = 1f; // 0..1 mix/strength

	// Compares keys captured under `lock` right before the sort (see
	// snapshot()), not the live volatile fields: JS writes y/zIndex/scale
	// mid-sort, and an inconsistent comparator makes TimSort throw
	// "Comparison method violates its general contract" on the GL thread.
	private static final Comparator<Sprite> BY_Z = new Comparator<Sprite>() {
		@Override
		public int compare(Sprite a, Sprite b)
		{
			int z = Integer.compare(a.sortZ, b.sortZ);
			if (z != 0) {
				return z;
			}
			if (a.sortYSort && b.sortYSort) {
				return Float.compare(a.sortBottom, b.sortBottom);
			}
			return 0;
		}
	};

	private static void captureSortKeys(Sprite s)
	{
		s.sortZ = s.zIndex;
		s.sortYSort = s.ySort;
		s.sortBottom = s.y + s.drawHeight() * Math.abs(s.scaleY) * (1f - s.anchorY);
	}

	/** Reads every z once, then a stable insertion sort — the side lists are tiny. */
	private static <T> void sortByZ(List<T> list, ZKey<T> key)
	{
		int n = list.size();
		int[] keys = new int[n];
		for (int i = 0; i < n; i++) {
			keys[i] = key.z(list.get(i));
		}
		for (int i = 1; i < n; i++) {
			T item = list.get(i);
			int k = keys[i];
			int j = i - 1;
			while (j >= 0 && keys[j] > k) {
				list.set(j + 1, list.get(j));
				keys[j + 1] = keys[j];
				j--;
			}
			list.set(j + 1, item);
			keys[j + 1] = k;
		}
	}

	/** True while a cached z-ordered copy is still in order (a zIndex may have been written since). */
	private static <T> boolean sortedByZ(List<T> list, ZKey<T> key)
	{
		for (int i = 1; i < list.size(); i++) {
			if (key.z(list.get(i - 1)) > key.z(list.get(i))) {
				return false;
			}
		}
		return true;
	}

	private interface ZKey<T> {
		int z(T item);
	}

	private static final ZKey<ParticleEmitter> EMITTER_Z = new ZKey<ParticleEmitter>() {
		@Override
		public int z(ParticleEmitter e)
		{
			return e.zIndex;
		}
	};
	private static final ZKey<Rope> ROPE_Z = new ZKey<Rope>() {
		@Override
		public int z(Rope r)
		{
			return r.zIndex;
		}
	};
	private static final ZKey<TileLayer> LAYER_Z = new ZKey<TileLayer>() {
		@Override
		public int z(TileLayer l)
		{
			return l.zIndex;
		}
	};

	private volatile boolean hasYSort = false;

	/** Re-scan for ySort sprites; while any exist, draw order re-sorts every frame. */
	public void recomputeYSort()
	{
		synchronized (lock) {
			for (Sprite s : sprites) {
				if (s.ySort) {
					hasYSort = true;
					return;
				}
			}
			hasYSort = false;
		}
	}

	// This scene's built-in pixel font, shared by every default-font text
	// sprite in the view — one instance per scene, because the font's GL
	// texture belongs to this view's context (a global one would go stale
	// when another GameView creates its own context).
	private volatile BitmapFont defaultFont;

	/** Also used by the debug HUD, which shares this one texture rather
	 *  than uploading a second copy of the same 1.2 KB atlas. */
	public synchronized BitmapFont defaultFont()
	{
		BitmapFont font = defaultFont;
		if (font == null) {
			font = DefaultFont.create();
			defaultFont = font;
		}
		return font;
	}

	/** Points default-font text at this scene's own font instance. */
	public void resolveTextFont(Sprite sprite)
	{
		if (sprite instanceof TextSprite && ((TextSprite) sprite).usesDefaultFont) {
			((TextSprite) sprite).setFont(defaultFont());
		}
	}

	public void add(Sprite sprite)
	{
		synchronized (lock) {
			if (!sprites.contains(sprite)) {
				sprites.add(sprite);
				sprite.scene = this;
				resolveTextFont(sprite);
				zOrderDirty = true;
				if (sprite.ySort) {
					hasYSort = true;
				}
			}
		}
	}

	/** Adds a group in one protected scene mutation. */
	public void addAll(List<Sprite> newSprites, List<ParticleEmitter> newEmitters, List<Rope> newRopes,
					   List<TileLayer> newLayers)
	{
		synchronized (lock) {
			boolean spritesAdded = false;
			for (Sprite sprite : newSprites) {
				if (sprite != null && !sprites.contains(sprite)) {
					sprites.add(sprite);
					sprite.scene = this;
					resolveTextFont(sprite);
					spritesAdded = true;
					if (sprite.ySort) {
						hasYSort = true;
					}
				}
			}
			for (ParticleEmitter emitter : newEmitters) {
				if (emitter != null && !emitters.contains(emitter)) {
					emitters.add(emitter);
					emittersDirty = true;
				}
			}
			for (Rope rope : newRopes) {
				if (rope != null && !ropes.contains(rope)) {
					ropes.add(rope);
					ropesDirty = true;
				}
			}
			for (TileLayer layer : newLayers) {
				if (layer != null && !tileLayers.contains(layer)) {
					tileLayers.add(layer);
					layersDirty = true;
				}
			}
			if (spritesAdded) {
				zOrderDirty = true;
			}
		}
	}

	public void remove(Sprite sprite)
	{
		synchronized (lock) {
			removeWithAttachments(sprite);
		}
	}

	/**
	 * Removes a sprite and, recursively, every sprite attached to it — a
	 * name tag or health bar never outlives its owner, and a chain (a hat
	 * on the tag) goes with it. Cycle-safe: a sprite no longer in the
	 * list is skipped. Caller holds `lock`.
	 */
	private void removeWithAttachments(Sprite sprite)
	{
		if (!sprites.remove(sprite)) {
			return;
		}
		zOrderDirty = true;
		if (followTarget == sprite) {
			followTarget = null; // the camera must not chase (or retain) a sprite that left
		}
		// Detach before a removed sprite can be reused, even while paused.
		if (track != null) {
			if (track.source == sprite) endMotionTrack();
			else if (track.target == sprite) track.hide();
		}
		if (motion != null && (motion.source == sprite || motion.target == sprite)) {
			endMotionCapture(false);
		}
		sprite.markImpactGatesStale();
		sprite.scene = null;
		sprite.attachTarget = null;
		sprite.attachOpacity = 1f;
		List<Sprite> attached = null;
		for (Sprite s : sprites) {
			if (s.attachTarget == sprite) {
				if (attached == null) {
					attached = new ArrayList<>();
				}
				attached.add(s);
			}
		}
		if (attached != null) {
			for (Sprite s : attached) {
				removeWithAttachments(s);
			}
		}
	}

	public void clear()
	{
		synchronized (lock) {
			endMotionCapture(false);
			endMotionTrack();
			for (Sprite s : sprites) {
				s.markImpactGatesStale();
				s.scene = null;
				s.attachTarget = null;
				s.attachOpacity = 1f;
			}
			sprites.clear();
			zOrderDirty = true;
			followTarget = null;
		}
	}

	public void markZOrderDirty()
	{
		zOrderDirty = true;
	}

	public void addEmitter(ParticleEmitter emitter)
	{
		synchronized (lock) {
			if (!emitters.contains(emitter)) {
				emitters.add(emitter);
				emittersDirty = true;
			}
		}
	}

	public void removeEmitter(ParticleEmitter emitter)
	{
		synchronized (lock) {
			if (emitters.remove(emitter)) {
				emittersDirty = true;
			}
		}
	}

	/** Snapshot sorted by zIndex — a cached copy, rebuilt only when membership or order changed. Read-only. */
	public List<ParticleEmitter> emittersSnapshot()
	{
		synchronized (lock) {
			if (emittersDirty || !sortedByZ(orderedEmitters, EMITTER_Z)) {
				List<ParticleEmitter> copy = new ArrayList<>(emitters);
				sortByZ(copy, EMITTER_Z);
				orderedEmitters = copy;
				emittersDirty = false;
			}
			return orderedEmitters;
		}
	}

	public void addRope(Rope rope)
	{
		synchronized (lock) {
			if (!ropes.contains(rope)) {
				ropes.add(rope);
				ropesDirty = true;
			}
		}
	}

	public void removeRope(Rope rope)
	{
		synchronized (lock) {
			if (ropes.remove(rope)) {
				ropesDirty = true;
			}
		}
	}

	/** Snapshot sorted by zIndex — a cached copy, rebuilt only when membership or order changed. Read-only. */
	public List<Rope> ropesSnapshot()
	{
		synchronized (lock) {
			if (ropesDirty || !sortedByZ(orderedRopes, ROPE_Z)) {
				List<Rope> copy = new ArrayList<>(ropes);
				sortByZ(copy, ROPE_Z);
				orderedRopes = copy;
				ropesDirty = false;
			}
			return orderedRopes;
		}
	}

	/** Cheap membership test for the touch thread (drag tethering). */
	public boolean hasRopes()
	{
		synchronized (lock) {
			return !ropes.isEmpty();
		}
	}

	public void addTileLayer(TileLayer layer)
	{
		synchronized (lock) {
			if (!tileLayers.contains(layer)) {
				tileLayers.add(layer);
				layersDirty = true;
			}
		}
	}

	public void removeTileLayer(TileLayer layer)
	{
		synchronized (lock) {
			if (tileLayers.remove(layer)) {
				layersDirty = true;
			}
		}
	}

	/** Snapshot sorted by zIndex — a cached copy, rebuilt only when membership or order changed. Read-only. */
	public List<TileLayer> tileLayersSnapshot()
	{
		synchronized (lock) {
			if (layersDirty || !sortedByZ(orderedLayers, LAYER_Z)) {
				List<TileLayer> copy = new ArrayList<>(tileLayers);
				sortByZ(copy, LAYER_Z);
				orderedLayers = copy;
				layersDirty = false;
			}
			return orderedLayers;
		}
	}

	/**
	 * Snapshot in draw order (back to front), re-sorted every call while
	 * ySort sprites exist. GL thread, once per frame. Caller holds no lock
	 * and must not mutate the list.
	 */
	public List<Sprite> snapshot()
	{
		return snapshot(hasYSort);
	}

	/**
	 * The current draw order without a ySort re-sort: the order of the last
	 * drawn frame, refreshed only for membership/zIndex changes. For the
	 * touch thread (hit testing), which must not pay for a sort per event.
	 */
	public List<Sprite> orderedSnapshot()
	{
		return snapshot(false);
	}

	private List<Sprite> snapshot(boolean resort)
	{
		synchronized (lock) {
			if (zOrderDirty || resort) {
				for (int i = 0, n = sprites.size(); i < n; i++) {
					captureSortKeys(sprites.get(i));
				}
				Collections.sort(sprites, BY_Z);
				zOrderDirty = false;
				ordered = new ArrayList<>(sprites);
			}
			return ordered;
		}
	}

	/** Plain copy for queries that don't care about draw order (raycast, pathfinding). */
	public List<Sprite> unorderedSnapshot()
	{
		synchronized (lock) {
			return new ArrayList<>(sprites);
		}
	}

	private final float[] aabbA = new float[4];
	private final float[] aabbB = new float[4];
	private final float[] centerA = new float[2];
	private final float[] centerB = new float[2];

	// sweptHit result: entry time in 0..1, entry axis (0 = x, 1 = y)
	private final float[] boxA = new float[5];   // oriented hitbox: cx, cy, hx, hy, radians
	private final float[] boxB = new float[5];
	private final float[] satAxes = new float[8];
	private final float[] contact = new float[3]; // nx, ny, penetration
	private final float[] impactPoint = new float[2];
	private final float[] impactBox = new float[5];
	private final float[] impactAabb = new float[4];

	// Allowed penetration, in pixels. A body resting on a solid is pulled
	// into it by gravity every frame — at 1400 px/s² and 60 fps that is
	// 0.39 px of sink — and shoving it back out in full, 60 times a second,
	// is what makes a settled pile tremble. Overlaps under this are left
	// alone; the closing velocity is still cancelled, so the sink can never
	// grow past it. Big enough to swallow a frame of gravity, small enough
	// to stay invisible.
	private static final float SLOP = 0.5f;

	// Floor for `mass` in the push resolver, so a stray 0 never divides by
	// zero (the proxy already refuses non-positive values).
	private static final float MIN_MASS = 1e-3f;
	private final float[] sweptResult = new float[2];

	/**
	 * Swept AABB: does a point moving from (cx, cy) by (dx, dy) this frame
	 * cross the box? Callers inflate the box by the mover's half extents
	 * (Minkowski sum), turning box-vs-box sweeping into this segment test
	 * (slab method). Catches fast movers that would tunnel straight
	 * through thin targets between frames. GL thread only.
	 */
	/** Segment vs circle, same frame as the caller: smallest t in [0,1], or
	 *  -1 when it misses. Starting inside counts as t = 0. */
	private float segmentVsCircle(float px, float py, float dx, float dy,
								  float cx, float cy, float radius)
	{
		float fx = px - cx;
		float fy = py - cy;
		if (fx * fx + fy * fy <= radius * radius) {
			return 0f;
		}
		float a = dx * dx + dy * dy;
		float b = 2f * (fx * dx + fy * dy);
		float c = fx * fx + fy * fy - radius * radius;
		float disc = b * b - 4f * a * c;
		if (a < 1e-6f || disc < 0f) {
			return -1f;
		}
		float t = (-b - (float) Math.sqrt(disc)) / (2f * a);
		return (t >= 0f && t <= 1f) ? t : -1f;
	}

	private boolean sweptHit(float cx, float cy, float dx, float dy,
							 float minX, float minY, float maxX, float maxY)
	{
		return segmentVsAabb(cx, cy, dx, dy, minX, minY, maxX, maxY, sweptResult);
	}

	/** The slab test itself, writing {entry time, entry axis} into result —
	 *  static so raycast() can run it from the JS thread with its own
	 *  buffer, never racing the GL thread's sweptResult. */
	private static boolean segmentVsAabb(float cx, float cy, float dx, float dy,
										 float minX, float minY, float maxX, float maxY,
										 float[] result)
	{
		float tmin = 0f;
		float tmax = 1f;
		float axis = 0f;
		if (dx > -1e-6f && dx < 1e-6f) {
			if (cx < minX || cx > maxX) {
				return false;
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
				return false;
			}
		}
		if (dy > -1e-6f && dy < 1e-6f) {
			if (cy < minY || cy > maxY) {
				return false;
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
				axis = 1f;
			}
			if (t2 < tmax) {
				tmax = t2;
			}
			if (tmin > tmax) {
				return false;
			}
		}
		result[0] = tmin;
		result[1] = axis;
		return true;
	}

	/** One row of spritesNear: a sprite and its hit-center distance to the query point. */
	public static final class NearHit
	{
		public final Sprite sprite;
		public final float distance;

		NearHit(Sprite sprite, float distance)
		{
			this.sprite = sprite;
			this.distance = distance;
		}
	}

	/** Whether a sprite takes part in a spatial query: visible, tagged,
	 *  in world space, and in `groups` when a filter is given. */
	private static boolean queryable(Sprite s, Set<String> groups)
	{
		String group = s.collisionGroup;
		return group != null && s.visible && !s.screenFixed
			&& (groups == null || groups.isEmpty() || groups.contains(group));
	}

	/**
	 * gameView.spritesInRect: every queryable sprite whose hitbox overlaps
	 * the world rect, in draw order. Circles and turned rects use their
	 * real shape, plain rects their AABB. Like raycast, a discrete
	 * JS-initiated query: safe from any thread, own scratch.
	 */
	public List<Sprite> spritesInRect(float minX, float minY, float maxX, float maxY,
									  Set<String> groups)
	{
		List<Sprite> hits = new ArrayList<>();
		float[] box = new float[5];
		float[] center = new float[2];
		for (Sprite s : orderedSnapshot()) {
			if (!queryable(s, groups)) {
				continue;
			}
			boolean inside;
			if (s.circleHitbox) {
				s.hitCenter(center);
				inside = circleTouchesRect(center[0], center[1], s.hitRadius(), minX, minY, maxX, maxY);
			} else if (s.obbHitbox) {
				s.hitBox(box);
				inside = rectTouchesObb(minX, minY, maxX, maxY, box);
			} else {
				s.computeAABB(box);
				inside = box[0] < maxX && box[2] > minX && box[1] < maxY && box[3] > minY;
			}
			if (inside) {
				hits.add(s);
			}
		}
		return hits;
	}

	/**
	 * gameView.spritesNear: every queryable sprite whose hitbox comes
	 * within `radius` of the point, nearest hit center first. The
	 * distance is measured to the hit center, so the sort is stable for
	 * a ring of equal targets.
	 */
	public List<NearHit> spritesNear(float x, float y, float radius, Set<String> groups)
	{
		List<NearHit> hits = new ArrayList<>();
		float[] box = new float[5];
		float[] center = new float[2];
		float[] contact = new float[3];
		for (Sprite s : unorderedSnapshot()) {
			if (!queryable(s, groups)) {
				continue;
			}
			s.hitCenter(center);
			boolean inside;
			if (s.circleHitbox) {
				float reach = radius + s.hitRadius();
				float dx = center[0] - x;
				float dy = center[1] - y;
				inside = dx * dx + dy * dy < reach * reach;
			} else if (s.obbHitbox) {
				s.hitBox(box);
				inside = circleVsObb(x, y, radius, box, 0f, 0f, contact);
			} else {
				s.computeAABB(box);
				inside = circleTouchesRect(x, y, radius, box[0], box[1], box[2], box[3]);
			}
			if (inside) {
				hits.add(new NearHit(s, (float) Math.hypot(center[0] - x, center[1] - y)));
			}
		}
		// distance is final per row, so the comparator never reads a live field
		Collections.sort(hits, (a, b) -> Float.compare(a.distance, b.distance));
		return hits;
	}

	/**
	 * gameView.spriteAt: the topmost queryable sprite whose hitbox
	 * contains the point, or null. Unlike touch hit-testing this reads
	 * the collision shape, not the drawn rect, and ignores touchEnabled.
	 */
	public Sprite spriteAt(float x, float y, Set<String> groups)
	{
		List<Sprite> list = orderedSnapshot();
		float[] box = new float[5];
		float[] center = new float[2];
		for (int i = list.size() - 1; i >= 0; i--) {
			Sprite s = list.get(i);
			if (!queryable(s, groups)) {
				continue;
			}
			if (s.circleHitbox) {
				s.hitCenter(center);
				float r = s.hitRadius();
				float dx = x - center[0];
				float dy = y - center[1];
				if (dx * dx + dy * dy <= r * r) {
					return s;
				}
			} else if (s.obbHitbox) {
				s.hitBox(box);
				if (pointInObb(x, y, box)) {
					return s;
				}
			} else {
				s.computeAABB(box);
				if (x >= box[0] && x <= box[2] && y >= box[1] && y <= box[3]) {
					return s;
				}
			}
		}
		return null;
	}

	private static boolean circleTouchesRect(float cx, float cy, float r,
											 float minX, float minY, float maxX, float maxY)
	{
		float closestX = Math.min(Math.max(cx, minX), maxX);
		float closestY = Math.min(Math.max(cy, minY), maxY);
		float dx = cx - closestX;
		float dy = cy - closestY;
		return dx * dx + dy * dy < r * r;
	}

	/** Point inside a turned box: take the point into the box's frame. */
	private static boolean pointInObb(float px, float py, float[] box)
	{
		float cos = (float) Math.cos(box[4]);
		float sin = (float) Math.sin(box[4]);
		float rx = px - box[0];
		float ry = py - box[1];
		float lx = rx * cos + ry * sin;
		float ly = -rx * sin + ry * cos;
		return Math.abs(lx) <= box[2] && Math.abs(ly) <= box[3];
	}

	/**
	 * Separating-axis test of an axis-aligned rect against a turned box.
	 * Self-contained (unlike obbVsObb, which shares the GL thread's
	 * scratch) so a query thread can run it at any time.
	 */
	private static boolean rectTouchesObb(float minX, float minY, float maxX, float maxY, float[] box)
	{
		float hw = (maxX - minX) / 2f;
		float hh = (maxY - minY) / 2f;
		float dx = box[0] - (minX + maxX) / 2f;
		float dy = box[1] - (minY + maxY) / 2f;
		float cos = (float) Math.cos(box[4]);
		float sin = (float) Math.sin(box[4]);
		float absCos = Math.abs(cos);
		float absSin = Math.abs(sin);
		// the world axes: how far the turned box reaches along x and y
		if (Math.abs(dx) >= hw + box[2] * absCos + box[3] * absSin
				|| Math.abs(dy) >= hh + box[2] * absSin + box[3] * absCos) {
			return false;
		}
		// the box's own axes: how far the rect reaches along each
		float along = dx * cos + dy * sin;
		if (Math.abs(along) >= box[2] + hw * absCos + hh * absSin) {
			return false;
		}
		along = -dx * sin + dy * cos;
		return Math.abs(along) < box[3] + hw * absSin + hh * absCos;
	}

	/**
	 * One-shot segment query from (x0, y0) to (x1, y1) against every
	 * visible sprite carrying a collisionGroup in `groups` (null or empty
	 * = any tagged sprite). Returns the nearest hit sprite with
	 * {x, y, distance, normalX, normalY} written into `out`, or null for
	 * a clear ray. Rect hitboxes use the slab test on their AABB, circle
	 * hitboxes an exact ray/circle intersection; screenFixed sprites are
	 * skipped (they live in surface, not world, coordinates). A ray that
	 * starts inside a hitbox reports that sprite at distance 0.
	 *
	 * Safe from any thread — it's meant for discrete JS-initiated checks
	 * (line of sight on an AI timer, ground probes, hitscan weapons), not
	 * per-frame polling, and allocates its own scratch instead of sharing
	 * the GL thread's buffers.
	 */
	public Sprite raycast(float x0, float y0, float x1, float y1,
						  Set<String> groups, float[] out)
	{
		float dx = x1 - x0;
		float dy = y1 - y0;
		float rayLength = (float) Math.hypot(dx, dy);
		float[] box = new float[4];
		float[] rayBox = new float[5];
		float[] center = new float[2];
		float[] entry = new float[2];
		float bestT = Float.MAX_VALUE;
		Sprite best = null;
		float bestNormalX = 0f;
		float bestNormalY = 0f;
		for (Sprite s : unorderedSnapshot()) {
			String group = s.collisionGroup;
			if (group == null || !s.visible || s.screenFixed
					|| (groups != null && !groups.isEmpty() && !groups.contains(group))) {
				continue;
			}
			if (s.circleHitbox) {
				// Ray vs circle: solve |P0 + t*d - C|^2 = r^2 for the
				// smallest t in [0, 1]
				s.hitCenter(center);
				float r = s.hitRadius();
				float fx = x0 - center[0];
				float fy = y0 - center[1];
				float t;
				if (fx * fx + fy * fy <= r * r) {
					t = 0f; // started inside
				} else {
					float a = dx * dx + dy * dy;
					float b = 2f * (fx * dx + fy * dy);
					float c = fx * fx + fy * fy - r * r;
					float disc = b * b - 4f * a * c;
					if (a < 1e-6f || disc < 0f) {
						continue;
					}
					t = (-b - (float) Math.sqrt(disc)) / (2f * a);
					if (t < 0f || t > 1f) {
						continue;
					}
				}
				if (t < bestT) {
					bestT = t;
					best = s;
					float hx = x0 + dx * t;
					float hy = y0 + dy * t;
					float nl = (float) Math.hypot(hx - center[0], hy - center[1]);
					bestNormalX = (nl > 1e-6f) ? (hx - center[0]) / nl : 0f;
					bestNormalY = (nl > 1e-6f) ? (hy - center[1]) / nl : 0f;
				}
			} else if (s.circleHitbox == false && s.obbHitbox) {
				// Ray vs a turned rect: take the ray into the box's frame,
				// run the same slab test, rotate the normal back out
				s.hitBox(rayBox);
				float bc = (float) Math.cos(rayBox[4]);
				float bs = (float) Math.sin(rayBox[4]);
				float rx = x0 - rayBox[0];
				float ry = y0 - rayBox[1];
				float lx = rx * bc + ry * bs;
				float ly = -rx * bs + ry * bc;
				float ldx = dx * bc + dy * bs;
				float ldy = -dx * bs + dy * bc;
				if (!segmentVsAabb(lx, ly, ldx, ldy,
						-rayBox[2], -rayBox[3], rayBox[2], rayBox[3], entry)) {
					continue;
				}
				if (entry[0] < bestT) {
					bestT = entry[0];
					best = s;
					float lnx, lny;
					if (entry[1] == 0f) {
						lnx = (ldx > 0f) ? -1f : (ldx < 0f) ? 1f : 0f;
						lny = 0f;
					} else {
						lnx = 0f;
						lny = (ldy > 0f) ? -1f : (ldy < 0f) ? 1f : 0f;
					}
					bestNormalX = lnx * bc - lny * bs;
					bestNormalY = lnx * bs + lny * bc;
				}
			} else {
				s.computeAABB(box);
				if (!segmentVsAabb(x0, y0, dx, dy, box[0], box[1], box[2], box[3], entry)) {
					continue;
				}
				if (entry[0] < bestT) {
					bestT = entry[0];
					best = s;
					if (entry[1] == 0f) {
						bestNormalX = (dx > 0f) ? -1f : (dx < 0f) ? 1f : 0f;
						bestNormalY = 0f;
					} else {
						bestNormalX = 0f;
						bestNormalY = (dy > 0f) ? -1f : (dy < 0f) ? 1f : 0f;
					}
				}
			}
		}
		if (best == null) {
			return null;
		}
		out[0] = x0 + dx * bestT;
		out[1] = y0 + dy * bestT;
		out[2] = rayLength * bestT;
		out[3] = bestNormalX;
		out[4] = bestNormalY;
		return best;
	}

	/**
	 * Grid A* path query (gameView.findPath): rasterizes the visible
	 * sprites whose collisionGroup is in `groups` (null/empty = any tagged
	 * sprite) into a blocked/free grid inside the bounds rect, inflated by
	 * `clearance` px, and returns simplified waypoints as a flat
	 * {x0, y0, x1, y1, ...} array, or null when no route exists. Like
	 * raycast(), a discrete JS-initiated query, safe from any thread.
	 */
	public float[] findPath(float startX, float startY, float goalX, float goalY,
							Set<String> groups, float cellSize, float clearance,
							float minX, float minY, float maxX, float maxY,
							boolean diagonals, boolean simplify)
	{
		return Pathfinder.find(unorderedSnapshot(), tileLayersSnapshot(), groups, startX, startY, goalX, goalY,
			cellSize, clearance, minX, minY, maxX, maxY, diagonals, simplify);
	}

	/**
	 * Path-of-travel overlap test for swept sprites: did the mover's box
	 * cross the target's box at any point this frame? Relative motion, so
	 * a fast target can't slip past a slow bullet either.
	 */
	/** Circle centre segment against a box expanded by the circle radius. */
	private boolean sweptCircleBoxOverlap(float x, float y, float dx, float dy,
										 float hw, float hh, float radius)
	{
		// Two face strips and four corner disks form the rounded rectangle.
		if (sweptHit(x, y, dx, dy, -hw - radius, -hh, hw + radius, hh)
				|| sweptHit(x, y, dx, dy, -hw, -hh - radius, hw, hh + radius)) {
			return true;
		}
		for (int i = 0; i < 4; i++) {
			float cx = ((i & 1) == 0) ? -hw : hw;
			float cy = (i < 2) ? -hh : hh;
			if (segmentVsCircle(x, y, dx, dy, cx, cy, radius) >= 0f) {
				return true;
			}
		}
		return false;
	}

	private boolean sweptShapesOverlap(Sprite s, Sprite other, float otherOffsetX)
	{
		float dx = s.frameDeltaX - other.frameDeltaX;
		float dy = s.frameDeltaY - other.frameDeltaY;
		if (dx * dx + dy * dy < 1e-4f) {
			return false;
		}
		if (s.circleHitbox && other.circleHitbox) {
			s.hitCenter(centerA);
			shiftedHitCenter(other, otherOffsetX, centerB);
			// Relative segment against the Minkowski circle, not its bounding box.
			float fx = centerA[0] - centerB[0] - dx;
			float fy = centerA[1] - centerB[1] - dy;
			float t = Math.max(0f, Math.min(1f, -(fx * dx + fy * dy) / (dx * dx + dy * dy)));
			float px = fx + t * dx;
			float py = fy + t * dy;
			float radius = s.hitRadius() + other.hitRadius();
			return px * px + py * py < radius * radius;
		}
		if (s.circleHitbox || other.circleHitbox) {
			Sprite circle = s.circleHitbox ? s : other;
			Sprite rect = s.circleHitbox ? other : s;
			shiftedHitCenter(circle, circle == other ? otherOffsetX : 0f, centerA);
			float rectOffsetX = rect == other ? otherOffsetX : 0f;
			if (rect.obbHitbox) {
				shiftedHitBox(rect, rectOffsetX, boxB);
			} else {
				shiftedAABB(rect, rectOffsetX, aabbB);
				boxB[0] = (aabbB[0] + aabbB[2]) / 2f;
				boxB[1] = (aabbB[1] + aabbB[3]) / 2f;
				boxB[2] = (aabbB[2] - aabbB[0]) / 2f;
				boxB[3] = (aabbB[3] - aabbB[1]) / 2f;
				boxB[4] = 0f;
			}
			// Freeze the box at its end position and sweep the relative centre.
			float direction = circle == s ? 1f : -1f;
			dx *= direction;
			dy *= direction;
			float x = centerA[0] - boxB[0] - dx;
			float y = centerA[1] - boxB[1] - dy;
			float cos = (float) Math.cos(boxB[4]);
			float sin = (float) Math.sin(boxB[4]);
			return sweptCircleBoxOverlap(x * cos + y * sin, -x * sin + y * cos,
				dx * cos + dy * sin, -dx * sin + dy * cos,
				boxB[2], boxB[3], circle.hitRadius());
		}
		s.computeAABB(aabbA);
		shiftedAABB(other, otherOffsetX, aabbB);
		float hw = (aabbA[2] - aabbA[0]) / 2f;
		float hh = (aabbA[3] - aabbA[1]) / 2f;
		float cx = (aabbA[0] + aabbA[2]) / 2f - dx; // center at frame start
		float cy = (aabbA[1] + aabbA[3]) / 2f - dy;
		return sweptHit(cx, cy, dx, dy,
			aabbB[0] - hw, aabbB[1] - hh, aabbB[2] + hw, aabbB[3] + hh);
	}

	// Populate the shared contact normal and penetration for either resolver.
	private boolean boxContact(Sprite a, Sprite b, float bOffsetX)
	{
		a.hitBox(boxA);
		shiftedHitBox(b, bOffsetX, boxB);
		return obbVsObb(boxA, boxB, contact);
	}

	// Contact for a pair with at least one oriented box. The solver expects
	// a normal from b to a, while the circle test always points out of the box.
	private boolean orientedContact(Sprite a, Sprite b, float bOffsetX)
	{
		if (!a.circleHitbox && !b.circleHitbox) {
			return boxContact(a, b, bOffsetX);
		}
		Sprite circle = a.circleHitbox ? a : b;
		Sprite box = a.circleHitbox ? b : a;
		shiftedHitCenter(circle, circle == b ? bOffsetX : 0f, centerA);
		shiftedHitBox(box, box == b ? bOffsetX : 0f, boxB);
		if (!circleVsObb(centerA[0], centerA[1], circle.hitRadius(), boxB,
				circle.velocityX - box.velocityX, circle.velocityY - box.velocityY, contact)) {
			return false;
		}
		if (circle == b) {
			contact[0] = -contact[0];
			contact[1] = -contact[1];
		}
		return true;
	}

	/** Shape-aware overlap test (rect/rect, circle/circle, circle/rect,
	 *  and either of those against a rect that turns with its sprite). */
	private boolean shapesOverlap(Sprite a, Sprite b, float bOffsetX)
	{
		if (a.obbHitbox || b.obbHitbox) {
			return orientedContact(a, b, bOffsetX);
		}
		if (a.circleHitbox && b.circleHitbox) {
			a.hitCenter(centerA);
			shiftedHitCenter(b, bOffsetX, centerB);
			float dx = centerB[0] - centerA[0];
			float dy = centerB[1] - centerA[1];
			float r = a.hitRadius() + b.hitRadius();
			return dx * dx + dy * dy < r * r;
		}
		if (a.circleHitbox || b.circleHitbox) {
			Sprite circle = a.circleHitbox ? a : b;
			Sprite rect = a.circleHitbox ? b : a;
			shiftedHitCenter(circle, circle == b ? bOffsetX : 0f, centerA);
			shiftedAABB(rect, rect == b ? bOffsetX : 0f, aabbB);
			float closestX = Math.min(Math.max(centerA[0], aabbB[0]), aabbB[2]);
			float closestY = Math.min(Math.max(centerA[1], aabbB[1]), aabbB[3]);
			float dx = centerA[0] - closestX;
			float dy = centerA[1] - closestY;
			float r = circle.hitRadius();
			return dx * dx + dy * dy < r * r;
		}
		a.computeAABB(aabbA);
		shiftedAABB(b, bOffsetX, aabbB);
		return aabbA[0] < aabbB[2] && aabbA[2] > aabbB[0]
			&& aabbA[1] < aabbB[3] && aabbA[3] > aabbB[1];
	}

	/** Ticks physics, animations and tweens, then checks collisions. GL thread. */
	public void update(float dt)
	{
		dt *= Math.max(0f, timeScale);
		physicsTime += dt;
		// Last frame's draw order is good enough for ticking; the renderer
		// takes the one ySort re-sort of the frame right after this.
		List<Sprite> list = orderedSnapshot();
		for (int i = 0, n = list.size(); i < n; i++) {
			Sprite s = list.get(i);
			s.consumeImpactGatesStale(this);
			s.update(dt);
		}
		List<ParticleEmitter> emitters = emittersSnapshot();
		for (int i = 0, n = emitters.size(); i < n; i++) {
			emitters.get(i).update(dt);
		}
		// Ropes after sprites, so a dragged/physics-moved head is current
		List<Rope> ropes = ropesSnapshot();
		for (int i = 0, n = ropes.size(); i < n; i++) {
			ropes.get(i).update(dt);
		}
		skidTrail.update(dt);
		updateTimers(dt);
		wrapAndCollectTagged(list);
		broadphase.rebuild(tagged, worldWrapWidth());
		resolveSolids(list, tileLayersSnapshot());
		finishMotionAndAttachments(list);
		normalizeWrappedSprites(list);
		checkCollisions(list);
		if (dt > 0 && track != null) {
			synchronized (lock) {
				MotionTrack current = track;
				if (current != null) {
					if (current.source.scene != this) endMotionTrack();
					else {
						if (current.target != null && current.target.scene != this) current.hide();
						if (current.step(dt)) zOrderDirty = true;
					}
				}
			}
		}
		if (dt > 0 && motion != null) {
			synchronized (lock) {
				MotionCapture take = motion;
				if (take != null && (take.source.scene != this || (take.target != null && take.target.scene != this))) {
					endMotionCapture(false);
				} else if (take != null && take.step(physicsTime)) {
					zOrderDirty = true;
				}
			}
		}
		updateCamera(dt);
		updateShake(dt);
	}

	/** Zoom, dead-zone follow + bounds, after physics so the camera never lags. */
	private void updateCamera(float dt)
	{
		updateZoom(dt);
		updateFollow(dt);
		applyCameraBounds();
	}

	/**
	 * zoomTo tween. The scale is interpolated geometrically, so a zoom
	 * from 0.5x to 2x passes 1x at the halfway point instead of at a
	 * third of the way — a linear ramp through scale factors looks like
	 * it rushes the near end and crawls the far end.
	 */
	private void updateZoom(float dt)
	{
		if (zoomCancelRequested) {
			zoomCancelRequested = false;
			zoomActive = false;
		}
		if (zoomRequested) {
			zoomRequested = false;
			zoomFromScale = Math.max(0.0001f, cameraScale);
			zoomToScale = Math.max(0.0001f, zoomRequestScale);
			zoomLength = zoomRequestDuration;
			zoomCurve = zoomRequestEasing;
			zoomElapsed = 0f;
			zoomActive = true;
		}
		if (!zoomActive) {
			return;
		}
		zoomElapsed += dt;
		if (zoomLength <= 0f || zoomElapsed >= zoomLength) {
			cameraScale = zoomToScale;
			zoomActive = false;
			CameraListener listener = cameraListener;
			if (listener != null) {
				listener.onZoomComplete(zoomToScale);
			}
			return;
		}
		float t = Easing.apply(zoomCurve, (float) (zoomElapsed / zoomLength));
		cameraScale = zoomFromScale * (float) Math.pow(zoomToScale / zoomFromScale, t);
	}

	/** Eases the look-ahead lead toward the direction the target moves. */
	private void updateLookAhead(Sprite target, float dt)
	{
		float aheadX = followLookAheadX;
		float aheadY = followLookAheadY;
		if (aheadX <= 0f && aheadY <= 0f) {
			leadX = 0f;
			leadY = 0f;
			return;
		}
		if (dt <= 0f) {
			return; // frozen clock: hold the lead where it is
		}
		float wantX = 0f;
		float wantY = 0f;
		float vx = target.frameDeltaX / dt;
		float vy = target.frameDeltaY / dt;
		if (aheadX > 0f && Math.abs(vx) > LOOK_AHEAD_MIN_SPEED) {
			wantX = vx > 0f ? aheadX : -aheadX;
		}
		if (aheadY > 0f && Math.abs(vy) > LOOK_AHEAD_MIN_SPEED) {
			wantY = vy > 0f ? aheadY : -aheadY;
		}
		float smoothing = followLookAheadSmoothing;
		if (smoothing > 0f) {
			float factor = 1f - (float) Math.pow(1f - Math.min(0.99f, smoothing), dt * 60f);
			leadX += (wantX - leadX) * factor;
			leadY += (wantY - leadY) * factor;
		} else {
			leadX = wantX;
			leadY = wantY;
		}
	}

	private void updateFollow(float dt)
	{
		Sprite target = followTarget;
		float scale = Math.max(0.0001f, cameraScale);
		float visibleH = worldHeight / scale;
		if (target == null || visibleH <= 0f) {
			return;
		}
		if (target != lastFollowTarget) {
			lastFollowTarget = target;
			leadX = 0f; // a new target starts centered, not with the old lead
			leadY = 0f;
		}
		updateLookAhead(target, dt);
		// vertical dead-zone (fractions of the visible height)
		float top = visibleH * followTopFraction;
		float bottom = visibleH * followBottomFraction;
		float screenY = target.y + leadY - viewOriginY();
		float desiredY = cameraY;
		if (screenY < top) {
			desiredY += screenY - top;
		} else if (screenY > bottom) {
			desiredY += screenY - bottom;
		}
		if (desiredY > cameraMaxY) {
			desiredY = cameraMaxY;
		}
		// horizontal dead-zone, only when enabled via follow options
		float desiredX = cameraX;
		if (followLeftFraction >= 0f) {
			float visibleW = worldWidth / scale;
			float left = visibleW * followLeftFraction;
			float right = visibleW * followRightFraction;
			float targetX = (worldWrapXEnabled && target.wrapWorldX && !target.screenFixed)
				? nearestWorldX(target.x, viewOriginX() + visibleW * 0.5f) : target.x;
			float screenX = targetX + leadX - viewOriginX();
			if (screenX < left) {
				desiredX += screenX - left;
			} else if (screenX > right) {
				desiredX += screenX - right;
			}
		}
		float smoothing = followSmoothing;
		if (smoothing > 0f) {
			// time-corrected lerp: `smoothing` of the remaining distance per 1/60 s
			float factor = 1f - (float) Math.pow(1f - Math.min(0.99f, smoothing), dt * 60f);
			cameraX += (desiredX - cameraX) * factor;
			cameraY += (desiredY - cameraY) * factor;
		} else {
			cameraX = desiredX;
			cameraY = desiredY;
		}
	}

	/** Keeps the visible rect inside the bounds rect (centers if smaller). */
	private void applyCameraBounds()
	{
		if (!cameraBoundsEnabled) {
			return;
		}
		float scale = Math.max(0.0001f, cameraScale);
		float visibleW = worldWidth / scale;
		float visibleH = worldHeight / scale;
		float originX = viewOriginX();
		float originY = viewOriginY();
		float maxOriginX = boundsMaxX - visibleW;
		float maxOriginY = boundsMaxY - visibleH;
		float clampedX = (maxOriginX < boundsMinX)
			? (boundsMinX + maxOriginX) / 2f
			: Math.min(Math.max(originX, boundsMinX), maxOriginX);
		float clampedY = (maxOriginY < boundsMinY)
			? (boundsMinY + maxOriginY) / 2f
			: Math.min(Math.max(originY, boundsMinY), maxOriginY);
		if (!worldWrapXEnabled) {
			cameraX += clampedX - originX;
		}
		cameraY += clampedY - originY;
	}

	/**
	 * Camera shake: two fast, detuned sine waves scaled by a linear
	 * falloff — organic rumble instead of random jitter. The offset only
	 * shifts the projection (renderer), never cameraX/Y, so follow,
	 * bounds and touch mapping stay unaffected.
	 */
	private void updateShake(float dt)
	{
		float pending = pendingShakeStrength;
		if (pending >= 0f) {
			pendingShakeStrength = -1f;
			shakeStrength = pending;
			shakeDuration = Math.max(0.001f, pendingShakeDuration);
			shakeRemaining = shakeDuration;
			shakeTime = 0f;
		}
		if (shakeRemaining <= 0f) {
			shakeOffsetX = 0f;
			shakeOffsetY = 0f;
			return;
		}
		shakeRemaining -= dt;
		shakeTime += dt;
		float falloff = Math.max(0f, shakeRemaining / shakeDuration);
		shakeOffsetX = shakeStrength * falloff * (float) Math.sin(shakeTime * 71f);
		shakeOffsetY = shakeStrength * falloff * (float) Math.sin(shakeTime * 83f + 1.3f);
	}

	/** Collect collision candidates in scene order during the edge-wrap pass. */
	private void wrapAndCollectTagged(List<Sprite> list)
	{
		float w = worldWidth;
		float h = worldHeight;
		boolean worldWrap = worldWrapXEnabled;
		boolean wrap = worldWrap || (w > 0f && h > 0f);
		tagged.clear();
		for (int i = 0, n = list.size(); i < n; i++) {
			Sprite s = list.get(i);
			// The broadphase reads positions only once wrapping is complete.
			if (s.collisionGroup != null && s.visible) tagged.add(s);
			if (!wrap) continue;
			if (worldWrap && s.wrapWorldX && !s.screenFixed) {
				s.x = normalizeWorldX(s.x);
				// worldWrapX owns X. wrapAround can still own Y.
				if (s.wrapAround && h > 0f) {
					float marginY = s.drawHeight() * Math.abs(s.scaleY) / 2f;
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
			float marginX = s.drawWidth() * Math.abs(s.scaleX) / 2f;
			float marginY = s.drawHeight() * Math.abs(s.scaleY) / 2f;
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

	private void normalizeWrappedSprites(List<Sprite> list)
	{
		if (!worldWrapXEnabled) {
			return;
		}
		for (Sprite s : list) {
			if (s.wrapWorldX && !s.screenFixed) {
				s.x = normalizeWorldX(s.x);
			}
		}
	}

	private boolean wrapsWith(Sprite a, Sprite b)
	{
		return worldWrapXEnabled && a.wrapWorldX && b.wrapWorldX
			&& !a.screenFixed && !b.screenFixed;
	}

	/** Horizontal translation that places other on its nearest periodic image. */
	private float periodicOffsetX(Sprite reference, Sprite other)
	{
		return wrapsWith(reference, other) ? nearestWorldX(other.x, reference.x) - other.x : 0f;
	}

	private static void shiftedHitCenter(Sprite sprite, float offsetX, float[] out)
	{
		sprite.hitCenter(out);
		out[0] += offsetX;
	}

	private static void shiftedHitBox(Sprite sprite, float offsetX, float[] out)
	{
		sprite.hitBox(out);
		out[0] += offsetX;
	}

	private static void shiftedAABB(Sprite sprite, float offsetX, float[] out)
	{
		sprite.computeAABB(out);
		out[0] += offsetX;
		out[2] += offsetX;
	}

	/**
	 * Circle against an oriented rect. The circle's center is taken into the
	 * box's own frame, where the box is axis-aligned and the existing
	 * closest-point test applies unchanged; the contact normal is rotated
	 * back out at the end. out = { nx, ny, penetration }, normal pointing
	 * from the box toward the circle. False when they miss.
	 */
	private boolean circleVsObb(float cx, float cy, float r, float[] box,
								float vx, float vy, float[] out)
	{
		float cos = (float) Math.cos(box[4]);
		float sin = (float) Math.sin(box[4]);
		float rx = cx - box[0];
		float ry = cy - box[1];
		float lx = rx * cos + ry * sin;   // into the box's frame
		float ly = -rx * sin + ry * cos;
		float hx = box[2];
		float hy = box[3];
		float clampedX = Math.min(Math.max(lx, -hx), hx);
		float clampedY = Math.min(Math.max(ly, -hy), hy);
		float dx = lx - clampedX;
		float dy = ly - clampedY;
		float d2 = dx * dx + dy * dy;
		if (d2 >= r * r) {
			return false;
		}
		// A corner is a point, and a point cannot hold anything up. Left with
		// the corner-to-center normal, a ball landing on the tip of a turned
		// box takes the hit almost straight up: at high restitution it pops
		// into the air and hangs there, at low restitution the bounce falls
		// under the settle threshold and the ball perches on the point and
		// creeps off. Both read as the ball freezing. Resolving against the
		// face it is actually running into makes it glance off in a third of
		// a second instead.
		if (Math.abs(Math.abs(clampedX) - hx) < 1e-4f
				&& Math.abs(Math.abs(clampedY) - hy) < 1e-4f) {
			float lvx = vx * cos + vy * sin;
			float lvy = -vx * sin + vy * cos;
			float faceX = Math.signum(clampedX);
			float faceY = Math.signum(clampedY);
			boolean useX = (lvx * faceX) < (lvy * faceY); // the one it runs into
			float fnx = useX ? faceX : 0f;
			float fny = useX ? 0f : faceY;
			float gap = (lx * fnx + ly * fny) - (useX ? hx : hy);
			float pen = r - gap;
			if (pen > 0f) {
				out[0] = fnx * cos - fny * sin;
				out[1] = fnx * sin + fny * cos;
				out[2] = pen;
				return true;
			}
		}
		float lnx, lny, penetration;
		if (d2 > 1e-6f) {
			float d = (float) Math.sqrt(d2);
			lnx = dx / d;
			lny = dy / d;
			penetration = r - d;
		} else {
			// center inside the box — out through the nearest face
			float toLeft = lx + hx;
			float toRight = hx - lx;
			float toTop = ly + hy;
			float toBottom = hy - ly;
			float min = Math.min(Math.min(toLeft, toRight), Math.min(toTop, toBottom));
			lnx = (min == toLeft) ? -1f : (min == toRight) ? 1f : 0f;
			lny = (lnx != 0f) ? 0f : (min == toTop) ? -1f : 1f;
			penetration = min + r;
		}
		out[0] = lnx * cos - lny * sin;   // back into world space
		out[1] = lnx * sin + lny * cos;
		out[2] = penetration;
		return true;
	}

	/**
	 * Two oriented rects, by separating axes. Rectangles only need four
	 * candidate axes — each box's own two — and if the boxes overlap on all
	 * four, the smallest of those overlaps is the shortest way out. An
	 * unrotated box is just an oriented one at zero radians, so this also
	 * covers a plain rect against a tilted platform. out = { nx, ny,
	 * penetration }, normal pointing from b toward a. False when any axis
	 * separates them.
	 */
	private boolean obbVsObb(float[] a, float[] b, float[] out)
	{
		float ca = (float) Math.cos(a[4]);
		float sa = (float) Math.sin(a[4]);
		float cb = (float) Math.cos(b[4]);
		float sb = (float) Math.sin(b[4]);
		satAxes[0] = ca;   satAxes[1] = sa;    // a's own two axes
		satAxes[2] = -sa;  satAxes[3] = ca;
		satAxes[4] = cb;   satAxes[5] = sb;    // b's
		satAxes[6] = -sb;  satAxes[7] = cb;
		float dx = a[0] - b[0];
		float dy = a[1] - b[1];
		float best = Float.MAX_VALUE;
		float bestX = 0f;
		float bestY = 0f;
		for (int i = 0; i < 4; i++) {
			float nx = satAxes[i * 2];
			float ny = satAxes[i * 2 + 1];
			// how far each box reaches along this axis from its own center
			float ra = a[2] * Math.abs(nx * ca + ny * sa) + a[3] * Math.abs(-nx * sa + ny * ca);
			float rb = b[2] * Math.abs(nx * cb + ny * sb) + b[3] * Math.abs(-nx * sb + ny * cb);
			float along = dx * nx + dy * ny;
			float overlap = ra + rb - Math.abs(along);
			if (overlap <= 0f) {
				return false; // a separating axis: they cannot be touching
			}
			if (overlap < best) {
				best = overlap;
				float sign = (along < 0f) ? -1f : 1f; // orient from b toward a
				bestX = nx * sign;
				bestY = ny * sign;
			}
		}
		out[0] = bestX;
		out[1] = bestY;
		out[2] = best;
		return true;
	}

	/** Prepares one unilateral solid response for both possible receivers.
	 *  The acceleration term removes velocity produced by the native movement
	 *  model in this frame, leaving the incoming normal speed. */
	private void dispatchSolidImpact(Sprite mover, Sprite solid,
			float normalX, float normalY, float restitution)
	{
		if (!mover.solidImpactListening && !solid.solidImpactListening) {
			return;
		}
		float relativeVelocityX = mover.velocityX - solid.velocityX;
		float relativeVelocityY = mover.velocityY - solid.velocityY;
		float relativeAccelX = mover.frameAccelX - solid.frameAccelX;
		float relativeAccelY = mover.frameAccelY - solid.frameAccelY;
		float vn = relativeVelocityX * normalX + relativeVelocityY * normalY;
		float speed = 0f;
		if (vn < 0f) {
			float vnImpact = vn
				- (relativeAccelX * normalX + relativeAccelY * normalY);
			speed = Math.max(0f, -vnImpact);
		}
		boolean fireMover = mover.shouldEmitSolidImpact(solid, speed, physicsTime, this);
		boolean fireSolid = solid.shouldEmitSolidImpact(mover, speed, physicsTime, this);
		if (!fireMover && !fireSolid) {
			return;
		}

		if (mover.circleHitbox) {
			mover.hitCenter(centerA);
			impactPoint[0] = centerA[0] - normalX * mover.hitRadius();
			impactPoint[1] = centerA[1] - normalY * mover.hitRadius();
		} else {
			supportPoint(mover, -normalX, -normalY, impactPoint);
		}
		fireSolidImpact(mover, solid, normalX, normalY, speed, restitution, fireMover);
		fireSolidImpact(solid, mover, -normalX, -normalY, speed, restitution, fireSolid);
	}

	/** Push pairs use relative velocity and relative native acceleration. */
	private void dispatchBilateralSolidImpact(Sprite a, Sprite b,
			float normalX, float normalY, float restitution)
	{
		if (!a.solidImpactListening && !b.solidImpactListening) {
			return;
		}
		float relativeVelocityX = a.velocityX - b.velocityX;
		float relativeVelocityY = a.velocityY - b.velocityY;
		float relativeAccelX = a.frameAccelX - b.frameAccelX;
		float relativeAccelY = a.frameAccelY - b.frameAccelY;
		float vn = relativeVelocityX * normalX + relativeVelocityY * normalY;
		float speed = 0f;
		if (vn < 0f) {
			float vnImpact = vn
				- (relativeAccelX * normalX + relativeAccelY * normalY);
			speed = Math.max(0f, -vnImpact);
		}
		boolean fireA = a.shouldEmitSolidImpact(b, speed, physicsTime, this);
		boolean fireB = b.shouldEmitSolidImpact(a, speed, physicsTime, this);
		if (!fireA && !fireB) {
			return;
		}
		if (a.circleHitbox || b.circleHitbox) {
			Sprite circle = a.circleHitbox ? a : b;
			circle.hitCenter(centerA);
			// The normal points from b to a.
			float offset = circle == a ? -circle.hitRadius() : circle.hitRadius();
			impactPoint[0] = centerA[0] + normalX * offset;
			impactPoint[1] = centerA[1] + normalY * offset;
		} else {
			supportPoint(a, -normalX, -normalY, impactPoint);
		}
		fireSolidImpact(a, b, normalX, normalY, speed, restitution, fireA);
		fireSolidImpact(b, a, -normalX, -normalY, speed, restitution, fireB);
	}

	private void fireSolidImpact(Sprite receiver, Sprite other,
			float normalX, float normalY, float speed, float restitution, boolean fire)
	{
		if (!fire) {
			return;
		}
		Sprite.SpriteEventListener listener = receiver.eventListener;
		if (listener != null) {
			listener.onSolidImpact(receiver, other, impactPoint[0], impactPoint[1],
				normalX, normalY, speed, restitution);
		}
	}

	/** Support point on the receiver opposite its correction normal. A face
	 *  normal lands on the face midpoint; a corner contact is an approximation
	 *  for OBBs because the engine does not build a contact manifold. */
	private void supportPoint(Sprite sprite, float directionX, float directionY, float[] out)
	{
		final float epsilon = 1e-4f;
		if (sprite.obbHitbox) {
			sprite.hitBox(impactBox);
			float radians = impactBox[4];
			float axisXX = (float) Math.cos(radians);
			float axisXY = (float) Math.sin(radians);
			float axisYX = -axisXY;
			float axisYY = axisXX;
			float alongX = directionX * axisXX + directionY * axisXY;
			float alongY = directionX * axisYX + directionY * axisYY;
			out[0] = impactBox[0];
			out[1] = impactBox[1];
			if (Math.abs(alongX) > epsilon) {
				float sign = (alongX < 0f) ? -1f : 1f;
				out[0] += axisXX * impactBox[2] * sign;
				out[1] += axisXY * impactBox[2] * sign;
			}
			if (Math.abs(alongY) > epsilon) {
				float sign = (alongY < 0f) ? -1f : 1f;
				out[0] += axisYX * impactBox[3] * sign;
				out[1] += axisYY * impactBox[3] * sign;
			}
			return;
		}

		sprite.computeAABB(impactAabb);
		out[0] = (impactAabb[0] + impactAabb[2]) * 0.5f;
		out[1] = (impactAabb[1] + impactAabb[3]) * 0.5f;
		if (directionX < -epsilon) {
			out[0] = impactAabb[0];
		} else if (directionX > epsilon) {
			out[0] = impactAabb[2];
		}
		if (directionY < -epsilon) {
			out[1] = impactAabb[1];
		} else if (directionY > epsilon) {
			out[1] = impactAabb[3];
		}
	}

	/**
	 * Bilateral circle or oriented box solids: a pair that lists each other's groups and
	 * whose sprites are both in `solidMode: 'push'` is resolved once, not
	 * once per direction. Separation and the closing part of the relative
	 * velocity are shared by inverse mass — for two equal circles with
	 * restitution 1 that is a straight swap of the normal components,
	 * which is what a break shot needs; a heavy body barely notices a
	 * light one. Tangential velocity is untouched: no friction, no spin.
	 *
	 * Runs before the one-sided resolver, which skips push solids, so a
	 * pair is never corrected twice in a frame.
	 */
	private void resolveBilateralPairs(List<Sprite> list)
	{
		// A pair needs a collisionGroup on both sides: `tagged` suffices.
		// Each pair is handled once, from the side with the lower index.
		int n = tagged.size();
		for (int i = 0; i < n; i++) {
			Sprite a = tagged.get(i);
			Set<String> ga = a.solidWith;
			if ((!a.circleHitbox && !a.obbHitbox) || !a.visible || ga == null || ga.isEmpty()
					|| a.solidMode != Sprite.SOLID_PUSH) {
				continue;
			}
			List<Sprite> near = broadphase.queryShape(a);
			for (int j = 0, m = near.size(); j < m; j++) {
				Sprite b = near.get(j);
				if (b.taggedIndex <= i || !bilateralPair(a, b, ga)) {
					continue;
				}
				float nx, ny, penetration;
				if (a.obbHitbox || b.obbHitbox) {
					if (!orientedContact(a, b, periodicOffsetX(a, b))) {
						continue;
					}
					nx = contact[0];
					ny = contact[1];
					penetration = contact[2];
				} else {
					a.hitCenter(centerA);
					shiftedHitCenter(b, periodicOffsetX(a, b), centerB);
					float dx = centerA[0] - centerB[0];
					float dy = centerA[1] - centerB[1];
					float sum = a.hitRadius() + b.hitRadius();
					float d2 = dx * dx + dy * dy;
					if (d2 >= sum * sum) {
						continue;
					}
					if (d2 > 1e-6f) {
						float d = (float) Math.sqrt(d2);
						nx = dx / d;
						ny = dy / d;
						penetration = sum - d;
					} else {
						// concentric — the geometry carries no direction
						nx = 0f;
						ny = -1f;
						penetration = sum;
					}
				}
				// Share the separation by inverse mass instead of moving one
				// body all of it: the lighter body gives way
				float invMassA = 1f / Math.max(MIN_MASS, a.mass);
				float invMassB = 1f / Math.max(MIN_MASS, b.mass);
				float invMassSum = invMassA + invMassB;
				if (penetration > SLOP) {
					float shareA = penetration * invMassA / invMassSum;
					float shareB = penetration - shareA;
					a.x += nx * shareA;
					a.y += ny * shareA;
					b.x -= nx * shareB;
					b.y -= ny * shareB;
				}
				float e = Math.max(a.restitution, b.restitution);
				dispatchBilateralSolidImpact(a, b, nx, ny, e);
				float vn = (a.velocityX - b.velocityX) * nx
						 + (a.velocityY - b.velocityY) * ny;
				if (vn >= 0f) {
					continue; // already separating — leave the velocities alone
				}
				// One impulse along the normal, split by inverse mass: at
				// equal masses each body takes half of (1 + e) * vn, in
				// opposite directions. The springier of the two wins — the
				// same mix a body gets against a static surface.
				float impulse = -(1f + e) * vn / invMassSum;
				a.velocityX += impulse * invMassA * nx;
				a.velocityY += impulse * invMassA * ny;
				b.velocityX -= impulse * invMassB * nx;
				b.velocityY -= impulse * invMassB * ny;
			}
		}
	}

	/** Circles and oriented boxes in any combination, both visible, both in push mode, and each listing the
	 *  other's group. Anything less falls through to the ordinary one-sided
	 *  resolver, so `solidWith` keeps its old meaning by default — including
	 *  a one-way pairing, where only one side names the other. */
	private boolean bilateralPair(Sprite a, Sprite b, Set<String> ga)
	{
		if (!a.visible || a.solidMode != Sprite.SOLID_PUSH) {
			return false;
		}
		if (!b.visible || b.solidMode != Sprite.SOLID_PUSH) {
			return false;
		}
		Set<String> gb = b.solidWith;
		return (a.circleHitbox || a.obbHitbox) && (b.circleHitbox || b.obbHitbox)
			&& ga != null && gb != null
			&& a.collisionGroup != null && b.collisionGroup != null
			&& ga.contains(b.collisionGroup) && gb.contains(a.collisionGroup);
	}

	/**
	 * Platformer collision resolution: sprites with `solidWith` groups are
	 * pushed out of overlapping solids along the axis of least penetration.
	 * Landing on top zeroes downward velocity, sets onGround and fires the
	 * land callback on the ground-touch transition.
	 */
	private void resolveSolids(List<Sprite> list, List<TileLayer> layers)
	{
		resolveBilateralPairs(list);
		for (Sprite s : list) {
			Set<String> groups = s.solidWith;
			if (groups == null || groups.isEmpty() || !s.visible) {
				continue;
			}
			carryByGround(s);
			if (s.swept) {
				sweepAgainstSolids(s, list, layers, groups);
			}
			if (s.circleHitbox) {
				resolveCircleSolids(s, list, layers, groups);
				continue;
			}
			boolean wasOnGround = s.onGround;
			boolean grounded = false;
			Sprite groundedOn = null;
			int wasWall = s.wallSide;
			int wall = 0;
			Sprite wallOn = null;
			// The level comes first, moving solids on top of it
			int tiles = resolveTileRect(s, layers, groups);
			s.computeAABB(aabbA);
			List<Sprite> near = broadphase.query(s, aabbA[0], aabbA[1], aabbA[2], aabbA[3]);
			for (int i = 0, n = near.size(); i < n; i++) {
				Sprite solid = near.get(i);
				String group = solid.collisionGroup;
				if (solid == s || group == null || !solid.visible || !groups.contains(group)) {
					continue;
				}
				if (s.obbHitbox && bilateralPair(s, solid, groups)) {
					continue; // already resolved once as a pair
				}
				// Bounciness belongs to the contact, not to one side of it: the
				// springier of the two surfaces wins, the way Box2D mixes it.
				// Every solid defaults to 0, so a scene that never sets it on a
				// surface behaves exactly as before — but a floor can now be
				// given a bounce of its own without making the ball bouncy
				// everywhere else it touches.
				float e = Math.max(s.restitution, solid.restitution);
				float solidOffsetX = periodicOffsetX(s, solid);
				if (solid.obbHitbox || s.obbHitbox) {
					// Separating axes instead of the two screen axes, so a
					// tilted platform pushes along its own face — which is
					// what lets a rider slide down a slope instead of
					// standing on an invisible ledge.
					if (!boxContact(s, solid, solidOffsetX)) {
						continue;
					}
					float nx = contact[0];
					float ny = contact[1];
					float penetration = contact[2];
					if (solid.oneWay && (ny > -0.7f || s.velocityY < 0f)) {
						continue; // one-way: riders only catch on the upper face
					}
					if (penetration > SLOP) {
						s.x += nx * penetration;
						s.y += ny * penetration;
					}
					if (wallFromNormal(nx) != 0) {
						wall = wallFromNormal(nx);
						wallOn = solid;
					}
					dispatchSolidImpact(s, solid, nx, ny, e);
					float vn = s.velocityX * nx + s.velocityY * ny;
					if (vn < 0f) {
						float bounce = -vn * e;
						if (e > 0f && bounce > 40f) {
							s.velocityX -= (1f + e) * vn * nx;
							s.velocityY -= (1f + e) * vn * ny;
						} else {
							s.velocityX -= vn * nx;
							s.velocityY -= vn * ny;
							if (ny < -0.7f) {
								grounded = true;
								groundedOn = solid;
							}
						}
					}
					s.computeAABB(aabbA); // position changed — refresh for the next solid
					continue;
				}
				shiftedAABB(solid, solidOffsetX, aabbB);
				float overlapX = Math.min(aabbA[2], aabbB[2]) - Math.max(aabbA[0], aabbB[0]);
				float overlapY = Math.min(aabbA[3], aabbB[3]) - Math.max(aabbA[1], aabbB[1]);
				if (overlapX <= 0f || overlapY <= 0f) {
					continue;
				}
				boolean fromAbove = aabbA[1] + aabbA[3] < aabbB[1] + aabbB[3];
				if (solid.oneWay) {
					// pass-through except when falling onto the top edge:
					// the rider's bottom was above it last frame
					if (s.velocityY < 0f || aabbA[3] - s.frameDeltaY > aabbB[1] + 2f) {
						continue;
					}
					fromAbove = true; // one-way only ever resolves as a landing
				}
				if (overlapY <= overlapX || solid.oneWay) {
					// vertical resolution (compare AABB centers, *2 to avoid the division)
					if (fromAbove) {
						float normalX = 0f;
						float normalY = -1f;
						s.y -= overlapY; // hit the solid from above
						dispatchSolidImpact(s, solid, normalX, normalY, e);
						float bounce = (e > 0f && s.velocityY > 0f)
							? s.velocityY * e : 0f;
						if (bounce > 40f) {
							s.velocityY = -bounce; // rigid-body bounce
						} else {
							if (s.velocityY > 0f) {
								s.velocityY = 0f;
							}
							grounded = true;
							groundedOn = solid;
						}
					} else {
						float normalX = 0f;
						float normalY = 1f;
						s.y += overlapY; // bumped from below
						dispatchSolidImpact(s, solid, normalX, normalY, e);
						if (s.velocityY < 0f) {
							s.velocityY = (e > 0f) ? -s.velocityY * e : 0f;
						}
					}
				} else {
					// horizontal resolution (walls); bouncy sprites reflect,
					// others keep velocity so held-button movement resumes
					// as soon as the wall ends
					if (aabbA[0] + aabbA[2] < aabbB[0] + aabbB[2]) {
						float normalX = -1f;
						float normalY = 0f;
						s.x -= overlapX;
						wall = 1;
						wallOn = solid;
						dispatchSolidImpact(s, solid, normalX, normalY, e);
						if (e > 0f && s.velocityX > 0f) {
							s.velocityX = -s.velocityX * e;
						}
					} else {
						float normalX = 1f;
						float normalY = 0f;
						s.x += overlapX;
						wall = -1;
						wallOn = solid;
						dispatchSolidImpact(s, solid, normalX, normalY, e);
						if (e > 0f && s.velocityX < 0f) {
							s.velocityX = -s.velocityX * e;
						}
					}
				}
				s.computeAABB(aabbA); // position changed — refresh for the next solid
			}
			grounded |= (tiles & CONTACT_GROUND) != 0;
			if (wall == 0) {
				wall = wallFromContact(tiles);
			}
			finishContacts(s, wasOnGround, grounded, groundedOn, wasWall, wall, wallOn);
		}
	}

	/**
	 * Swept solid blocking: finds the earliest wall the sprite's movement
	 * crossed this frame and pulls the sprite back to the impact point,
	 * half a pixel past contact — the static resolver below then sees an
	 * ordinary touch and handles push-out, restitution, onGround and the
	 * land event exactly like a slow collision. Without this, a sprite
	 * faster than a solid is thick teleports straight through it.
	 *
	 * Two circle hitboxes sweep as circles: the Minkowski sum of two
	 * circles is a circle of radius r1 + r2, so the test is the same ray
	 * vs circle the raycast API solves. Every other pairing — including a
	 * circle against a rectangular solid — stays on the inflated-AABB
	 * Minkowski box.
	 */
	private void sweepAgainstSolids(Sprite s, List<Sprite> list, List<TileLayer> layers,
									Set<String> groups)
	{
		float dx = s.frameDeltaX;
		float dy = s.frameDeltaY;
		float len2 = dx * dx + dy * dy;
		if (len2 < 1e-4f) {
			return;
		}
		boolean circle = s.circleHitbox;
		float r = 0f;
		float cx, cy, hw = 0f, hh = 0f;
		if (circle) {
			s.hitCenter(centerA);
			r = s.hitRadius();
			cx = centerA[0] - dx; // center at frame start
			cy = centerA[1] - dy;
		} else {
			s.computeAABB(aabbA);
			hw = (aabbA[2] - aabbA[0]) / 2f;
			hh = (aabbA[3] - aabbA[1]) / 2f;
			cx = (aabbA[0] + aabbA[2]) / 2f - dx; // center at frame start
			cy = (aabbA[1] + aabbA[3]) / 2f - dy;
		}
		// Tile cells sweep on the inflated-AABB Minkowski box, circles too
		// (the same approximation a circle gets against a rect solid)
		float earliest = sweepAgainstTiles(s, layers, groups, cx, cy, dx, dy,
			circle ? r : hw, circle ? r : hh);
		float ex = circle ? r : hw;
		float ey = circle ? r : hh;
		List<Sprite> near = broadphase.query(s,
			Math.min(cx, cx + dx) - ex, Math.min(cy, cy + dy) - ey,
			Math.max(cx, cx + dx) + ex, Math.max(cy, cy + dy) + ey);
		for (int ti = 0, tn = near.size(); ti < tn; ti++) {
			Sprite solid = near.get(ti);
			String group = solid.collisionGroup;
			if (solid == s || group == null || !solid.visible || !groups.contains(group)
					|| solid.solidMode != Sprite.SOLID_BLOCK) {
				// contain would stop the ball against the OUTSIDE of the
				// boundary, and push bodies are meant to move — neither is a
				// wall, so neither belongs in a blocking sweep
				continue;
			}
			float solidOffsetX = periodicOffsetX(s, solid);
			if (solid.obbHitbox) {
				// Take the whole sweep into the box's frame, where the box is
				// axis-aligned again and the existing Minkowski segment test
				// applies unchanged.
				shiftedHitBox(solid, solidOffsetX, boxB);
				float bc = (float) Math.cos(boxB[4]);
				float bs = (float) Math.sin(boxB[4]);
				float rx = cx - boxB[0];
				float ry = cy - boxB[1];
				float lx = rx * bc + ry * bs;
				float ly = -rx * bs + ry * bc;
				float ldx = dx * bc + dy * bs;
				float ldy = -dx * bs + dy * bc;
				float best = Float.MAX_VALUE;
				if (circle) {
					// The Minkowski sum of a circle and a rect is a ROUNDED
					// rect: the box grown on each axis, plus a quarter circle
					// at each corner. Growing it as a square instead pokes out
					// by 1.41r along the diagonal — which is exactly where a
					// ball dropped on a turned box's tip arrives. It gets
					// stopped short of a contact that then never happens, and
					// hangs in mid-air for a quarter second until it drifts
					// off the phantom corner.
					if (sweptHit(lx, ly, ldx, ldy,
							-boxB[2] - r, -boxB[3], boxB[2] + r, boxB[3])) {
						best = sweptResult[0];
					}
					if (sweptHit(lx, ly, ldx, ldy,
							-boxB[2], -boxB[3] - r, boxB[2], boxB[3] + r)
							&& sweptResult[0] < best) {
						best = sweptResult[0];
					}
					for (int i = 0; i < 4; i++) {
						float ccx = ((i & 1) == 0) ? -boxB[2] : boxB[2];
						float ccy = (i < 2) ? -boxB[3] : boxB[3];
						float t = segmentVsCircle(lx, ly, ldx, ldy, ccx, ccy, r);
						if (t >= 0f && t < best) {
							best = t;
						}
					}
				} else if (sweptHit(lx, ly, ldx, ldy,
						-boxB[2] - hw, -boxB[3] - hh, boxB[2] + hw, boxB[3] + hh)) {
					best = sweptResult[0];
				}
				if (best == Float.MAX_VALUE || best <= 0f) {
					// t = 0 means the sprite was already touching when the
					// frame began, and you cannot tunnel out of a contact you
					// are already in. Pulling it back for that is what pins a
					// body resting on a slope: it is dragged back to where it
					// started every frame while its speed along the surface
					// keeps climbing, until it finally breaks loose and looks
					// like it was launched. The static resolver owns this case.
					continue;
				}
				if (solid.oneWay && (dy <= 0f || s.velocityY < 0f)) {
					continue; // one-way: only a fall onto the upper face counts
				}
				if (best < earliest) {
					earliest = best;
				}
				continue;
			}
			if (circle && solid.circleHitbox) {
				shiftedHitCenter(solid, solidOffsetX, centerB);
				float sum = r + solid.hitRadius();
				float fx = cx - centerB[0];
				float fy = cy - centerB[1];
				float t;
				if (fx * fx + fy * fy <= sum * sum) {
					continue; // already touching: nothing to sweep, see above
				} else {
					float a = dx * dx + dy * dy;
					float b = 2f * (fx * dx + fy * dy);
					float c = fx * fx + fy * fy - sum * sum;
					float disc = b * b - 4f * a * c;
					if (disc < 0f) {
						continue;
					}
					t = (-b - (float) Math.sqrt(disc)) / (2f * a);
					if (t < 0f || t > 1f) {
						continue;
					}
				}
				if (solid.oneWay) {
					// same top-face rule as the static resolver: the contact
					// normal has to point up out of the solid
					float hy = cy + dy * t - centerB[1];
					float nl = (float) Math.hypot(cx + dx * t - centerB[0], hy);
					float ny = (nl > 1e-6f) ? hy / nl : -1f;
					if (ny > -0.7f || s.velocityY < 0f) {
						continue;
					}
				}
				if (t < earliest) {
					earliest = t;
				}
				continue;
			}
			shiftedAABB(solid, solidOffsetX, aabbB);
			if (!sweptHit(cx, cy, dx, dy,
					aabbB[0] - hw, aabbB[1] - hh, aabbB[2] + hw, aabbB[3] + hh)) {
				continue;
			}
			float normalDelta = Math.abs(sweptResult[1] == 1f ? dy : dx);
			float normalStep = normalDelta * (1f - sweptResult[0]);
			boolean restingContact = sweptResult[0] * normalDelta < 0.001f
				&& normalStep <= 0.5f
				&& cx + dx >= aabbB[0] - hw && cx + dx <= aabbB[2] + hw
				&& cy + dy >= aabbB[1] - hh && cy + dy <= aabbB[3] + hh;
			if (sweptResult[0] <= 0f || restingContact) {
				// Float round-off can leave a resting body microunits outside
				// the face (t > 0). Let the static resolver slide that contact.
				// Only shallow normal motion belongs to the static resolver;
				// deep entry and full crossings still require the sweep.
				// Already overlapping when the frame began. There is nothing
				// to sweep out of a contact you are already in, and pulling
				// the sprite back for it drags a resting body backwards every
				// frame while its speed along the surface keeps building.
				continue;
			}
			if (solid.oneWay
					&& (sweptResult[1] != 1f || dy <= 0f || s.velocityY < 0f)) {
				continue; // one-way: only falling onto the top face counts
			}
			if (sweptResult[0] < earliest) {
				earliest = sweptResult[0];
			}
		}
		if (earliest >= 1f) {
			return; // no crossing (end-position overlaps resolve statically)
		}
		float t = Math.min(1f, earliest + 0.5f / (float) Math.sqrt(len2));
		float back = 1f - t;
		s.x -= dx * back;
		s.y -= dy * back;
		// keep the carry delta honest in case something rides this sprite
		s.frameDeltaX -= dx * back;
		s.frameDeltaY -= dy * back;
	}

	/**
	 * Moving platforms carry: before resolving, the rider inherits the
	 * per-frame movement of the solid it stood on last frame, so it is
	 * carried sideways and stays glued on the way down instead of
	 * re-landing every frame. frameDelta excludes wrap teleports, and
	 * direct JS position writes never enter it, so a teleporting
	 * platform leaves its rider behind (as it should).
	 */
	private void carryByGround(Sprite s)
	{
		Sprite ground = s.groundSprite;
		if (ground == null || s.dragged) { // a held finger outranks the platform
			return;
		}
		if (!ground.visible || ground.scene != this) {
			s.groundSprite = null; // platform vanished under the rider
			return;
		}
		if (!ground.carryRiders) {
			return; // world-scroll terrain: the rider stays put
		}
		s.x += ground.frameDeltaX;
		s.y += ground.frameDeltaY;
	}

	/**
	 * Pins attached sprites to their targets' final positions — after
	 * physics and solid resolution, so a tag never lags its owner by a
	 * frame, and before collision checks, so an attached hitbox tests at
	 * its real position. Chains resolve parent-first via recursion
	 * (re-applying a parent is harmless, placement is absolute) and the
	 * depth cap breaks accidental cycles.
	 */
	private void finishMotionAndAttachments(List<Sprite> list)
	{
		for (Sprite s : list) {
			// Attachments read pose and opacity. Damping only changes velocity.
			s.finishDamping();
			if (s.attachTarget != null) {
				applyAttachment(s, 0);
			}
		}
	}

	private void applyAttachment(Sprite s, int depth)
	{
		Sprite target = s.attachTarget;
		if (target == null || target == s || target.scene != this) {
			return; // orphaned — keep the last applied state
		}
		if (target.attachTarget != null && depth < 8) {
			applyAttachment(target, depth + 1);
		}
		// Opacity inherits even while dragged; parent-first recursion
		// means a chain multiplies down correctly.
		s.attachOpacity = target.effectiveOpacity();
		if (s.dragged) {
			return; // held by a finger — the finger outranks the position
		}
		float ox = s.attachOffsetX;
		float oy = s.attachOffsetY;
		if (s.attachRotate) {
			double rad = Math.toRadians(target.rotation);
			float cos = (float) Math.cos(rad);
			float sin = (float) Math.sin(rad);
			float rx = ox * cos - oy * sin;
			oy = ox * sin + oy * cos;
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
				if (worldWrapXEnabled && target.wrapWorldX) {
					float scale = Math.max(0.0001f, cameraScale);
					float viewCenterX = viewOriginX() + worldWidth / scale * 0.5f;
					tx = nearestWorldX(tx, viewCenterX);
				}
				tx = worldToScreenX(tx);
				ty = worldToScreenY(ty);
			} else {
				tx = screenToWorldX(tx);
				ty = screenToWorldY(ty);
			}
		}
		s.x = tx + ox;
		s.y = ty + oy;
	}

	/**
	 * Circle-vs-solid resolution: the ball is pushed out along the contact
	 * normal, so it bounces off corners naturally. A solid that declares a
	 * circle hitbox is resolved as a circle — normal from center to center,
	 * no phantom faces or corners — and every other solid keeps the
	 * closest-point-on-AABB normal. Velocity reflects about the normal with
	 * restitution; small bounces come to rest and ground the sprite when
	 * the normal points up.
	 */
	private void resolveCircleSolids(Sprite s, List<Sprite> list, List<TileLayer> layers,
									 Set<String> groups)
	{
		boolean wasOnGround = s.onGround;
		boolean grounded = false;
		Sprite groundedOn = null;
		int wasWall = s.wallSide;
		Sprite wallOn = null;
		float r = s.hitRadius();
		// The level comes first, moving solids on top of it
		int tiles = resolveTileCircle(s, layers, groups, r);
		grounded = (tiles & CONTACT_GROUND) != 0;
		int wall = wallFromContact(tiles);
		List<Sprite> near = broadphase.queryShape(s);
		for (int i = 0, n = near.size(); i < n; i++) {
			Sprite solid = near.get(i);
			String group = solid.collisionGroup;
			if (solid == s || group == null || !solid.visible || !groups.contains(group)) {
				continue;
			}
			if (bilateralPair(s, solid, groups)) {
				continue; // already resolved once, in resolveBilateralPairs
			}
			// Bounciness belongs to the contact, not to one side of it: the
			// springier of the two surfaces wins, the way Box2D mixes it.
			// Every solid defaults to 0, so a scene that never sets it on a
			// surface behaves exactly as before — but a floor can now be
			// given a bounce of its own without making the ball bouncy
			// everywhere else it touches.
			float e = Math.max(s.restitution, solid.restitution);
			float solidOffsetX = periodicOffsetX(s, solid);
			s.hitCenter(centerA);
			float cx = centerA[0];
			float cy = centerA[1];
			float nx, ny, penetration;
			if (solid.solidMode == Sprite.SOLID_CONTAIN && solid.circleHitbox) {
				// Inward boundary: keep the ball's center within R - r of the
				// container's. The correcting normal points back toward the
				// center, so the whole tail below (push-out, restitution,
				// grounding on the lower arc, land) works unchanged.
				shiftedHitCenter(solid, solidOffsetX, centerB);
				float allowed = solid.hitRadius() - r;
				float dx = cx - centerB[0];
				float dy = cy - centerB[1];
				float d2 = dx * dx + dy * dy;
				if (allowed <= 0f || d2 <= allowed * allowed) {
					continue; // ball still inside, or it does not fit at all
				}
				float d = (float) Math.sqrt(d2);
				nx = -dx / d;
				ny = -dy / d;
				penetration = d - allowed;
			} else if (solid.obbHitbox) {
				// Rect that turns with its sprite: the normal comes out
				// perpendicular to the real face, not to a phantom axis
				shiftedHitBox(solid, solidOffsetX, boxB);
				if (!circleVsObb(cx, cy, r, boxB, s.velocityX, s.velocityY, contact)) {
					continue;
				}
				nx = contact[0];
				ny = contact[1];
				penetration = contact[2];
			} else if (solid.circleHitbox) {
				// Circle vs circle: the normal is the line between the two
				// centers and the overlap is r1 + r2 - d.
				shiftedHitCenter(solid, solidOffsetX, centerB);
				float sum = r + solid.hitRadius();
				float dx = cx - centerB[0];
				float dy = cy - centerB[1];
				float d2 = dx * dx + dy * dy;
				if (d2 >= sum * sum) {
					continue;
				}
				if (d2 > 1e-6f) {
					float d = (float) Math.sqrt(d2);
					nx = dx / d;
					ny = dy / d;
					penetration = sum - d;
				} else {
					// concentric — the geometry carries no direction, so pick
					// a fixed one rather than dividing by zero
					nx = 0f;
					ny = -1f;
					penetration = sum;
				}
			} else {
				shiftedAABB(solid, solidOffsetX, aabbB);
				float closestX = Math.min(Math.max(cx, aabbB[0]), aabbB[2]);
				float closestY = Math.min(Math.max(cy, aabbB[1]), aabbB[3]);
				float dx = cx - closestX;
				float dy = cy - closestY;
				float d2 = dx * dx + dy * dy;
				if (d2 >= r * r) {
					continue;
				}
				if (d2 > 1e-6f) {
					float d = (float) Math.sqrt(d2);
					nx = dx / d;
					ny = dy / d;
					penetration = r - d;
				} else {
					// center inside the solid — push out along the nearest face
					float toLeft = cx - aabbB[0];
					float toRight = aabbB[2] - cx;
					float toTop = cy - aabbB[1];
					float toBottom = aabbB[3] - cy;
					float min = Math.min(Math.min(toLeft, toRight), Math.min(toTop, toBottom));
					nx = (min == toLeft) ? -1f : (min == toRight) ? 1f : 0f;
					ny = (nx != 0f) ? 0f : (min == toTop) ? -1f : 1f;
					penetration = min + r;
				}
			}
			if (solid.oneWay && solid.solidMode == Sprite.SOLID_BLOCK
					&& (ny > -0.7f || s.velocityY < 0f)) {
				continue; // one-way: balls only land on the top face
			}
			if (penetration > SLOP) {
				s.x += nx * penetration;
				s.y += ny * penetration;
			}
			if (wallFromNormal(nx) != 0) {
				wall = wallFromNormal(nx);
				wallOn = solid;
			}
			dispatchSolidImpact(s, solid, nx, ny, e);
			float vn = s.velocityX * nx + s.velocityY * ny;
			if (vn < 0f) {
				float bounce = -vn * e;
				if (e > 0f && bounce > 40f) {
					s.velocityX -= (1f + e) * vn * nx;
					s.velocityY -= (1f + e) * vn * ny;
				} else {
					s.velocityX -= vn * nx;
					s.velocityY -= vn * ny;
					if (ny < -0.7f) {
						grounded = true;
						groundedOn = solid;
					}
				}
			}
		}
		finishContacts(s, wasOnGround, grounded, groundedOn, wasWall, wall, wallOn);
	}

	// --- Tile layer solids ---------------------------------------------------
	// A mover only ever looks at the cells under its own hitbox (plus one
	// ring for neighbor checks), so the cost is per contact, not per map.
	// The one thing a grid has that a list of sprite solids does not is
	// seams: two floor tiles side by side share an edge, and that edge is
	// not a face anything can hit. A face is only real when the cell across
	// it is not solid — the resolvers below push out through real faces
	// only, which is what keeps a rider from snagging on every tile
	// boundary it slides across.

	/**
	 * Rect mover vs the solid cells of every matching layer. Same push-out,
	 * restitution and one-way rules as a sprite solid; returns CONTACT_*
	 * bits: landed on a tile, pushed off a wall on the left/right. GL thread.
	 */
	private int resolveTileRect(Sprite s, List<TileLayer> layers, Set<String> groups)
	{
		int contact = 0;
		for (TileLayer layer : layers) {
			if (!layer.blocks(groups)) {
				continue;
			}
			float tw = layer.cellWidth();
			float th = layer.cellHeight();
			if (tw <= 0f || th <= 0f) {
				continue;
			}
			float e = Math.max(s.restitution, layer.restitution);
			s.computeAABB(aabbA);
			boolean wrapsLayer = wrapsTileLayer(s, layer);
			int c0 = (int) Math.floor((aabbA[0] - layer.x) / tw);
			int c1 = (int) Math.floor((aabbA[2] - layer.x) / tw);
			if (!wrapsLayer) {
				c0 = Math.max(0, c0);
				c1 = Math.min(layer.cols() - 1, c1);
			}
			int r0 = Math.max(0, (int) Math.floor((aabbA[1] - layer.y) / th));
			int r1 = Math.min(layer.rows() - 1, (int) Math.floor((aabbA[3] - layer.y) / th));
			for (int row = r0; row <= r1; row++) {
				for (int col = c0; col <= c1; col++) {
					byte flag = tileFlag(layer, col, row, wrapsLayer);
					if (flag == 0) {
						continue;
					}
					float bx0 = layer.x + col * tw;
					float by0 = layer.y + row * th;
					float bx1 = bx0 + tw;
					float by1 = by0 + th;
					float overlapX = Math.min(aabbA[2], bx1) - Math.max(aabbA[0], bx0);
					float overlapY = Math.min(aabbA[3], by1) - Math.max(aabbA[1], by0);
					if (overlapX <= 0f || overlapY <= 0f) {
						continue;
					}
					boolean fromAbove = aabbA[1] + aabbA[3] < by0 + by1;
					boolean fromLeft = aabbA[0] + aabbA[2] < bx0 + bx1;
					boolean vertical;
					if ((flag & FLAG_SOLID_MASK) == 0) {
						// one-way: pass-through except when falling onto the
						// top edge — the rider's bottom was above it last frame
						if (s.velocityY < 0f || aabbA[3] - s.frameDeltaY > by0 + 2f) {
							continue;
						}
						fromAbove = true;
						vertical = true;
					} else {
						boolean canY = fromAbove ? !tileSolid(layer, col, row - 1, wrapsLayer) : !tileSolid(layer, col, row + 1, wrapsLayer);
						boolean canX = fromLeft ? !tileSolid(layer, col - 1, row, wrapsLayer) : !tileSolid(layer, col + 1, row, wrapsLayer);
						if (!canX && !canY) {
							continue; // buried in the middle of a solid block
						}
						vertical = (overlapY <= overlapX && canY) || !canX;
					}
					if (vertical) {
						if (fromAbove) {
							s.y -= overlapY;
							float bounce = (e > 0f && s.velocityY > 0f) ? s.velocityY * e : 0f;
							if (bounce > 40f) {
								s.velocityY = -bounce;
							} else {
								if (s.velocityY > 0f) {
									s.velocityY = 0f;
								}
								contact |= CONTACT_GROUND;
							}
						} else {
							s.y += overlapY;
							if (s.velocityY < 0f) {
								s.velocityY = (e > 0f) ? -s.velocityY * e : 0f;
							}
						}
					} else if (fromLeft) {
						s.x -= overlapX;
						contact |= CONTACT_WALL_RIGHT;
						if (e > 0f && s.velocityX > 0f) {
							s.velocityX = -s.velocityX * e;
						}
					} else {
						s.x += overlapX;
						contact |= CONTACT_WALL_LEFT;
						if (e > 0f && s.velocityX < 0f) {
							s.velocityX = -s.velocityX * e;
						}
					}
					s.computeAABB(aabbA); // position changed — refresh for the next cell
				}
			}
		}
		return contact;
	}

	private boolean wrapsTileLayer(Sprite s, TileLayer layer)
	{
		return worldWrapXEnabled && s.wrapWorldX && !s.screenFixed
			&& layer.spansWorldX(worldWrapMinX, worldWrapWidth());
	}

	private static byte tileFlag(TileLayer layer, int col, int row, boolean wrapX)
	{
		int resolvedCol = wrapX ? Math.floorMod(col, layer.cols()) : col;
		return layer.flag(resolvedCol, row);
	}

	private static boolean tileSolid(TileLayer layer, int col, int row, boolean wrapX)
	{
		int resolvedCol = wrapX ? Math.floorMod(col, layer.cols()) : col;
		return layer.isSolid(resolvedCol, row);
	}

	private static final int FLAG_SOLID_MASK = TileLayer.FLAG_SOLID;

	// Contact bits reported by the tile resolvers
	private static final int CONTACT_GROUND = 1;
	private static final int CONTACT_WALL_LEFT = 2;
	private static final int CONTACT_WALL_RIGHT = 4;

	/** -1 / 1 for a wall-left / wall-right bit, else 0. */
	private static int wallFromContact(int contact)
	{
		return (contact & CONTACT_WALL_LEFT) != 0 ? -1 : (contact & CONTACT_WALL_RIGHT) != 0 ? 1 : 0;
	}

	/** Side of a wall from a contact normal: mostly horizontal normals
	 *  pushing left mean the wall is on the right, and vice versa. */
	private static int wallFromNormal(float nx)
	{
		return (nx < -0.7f) ? 1 : (nx > 0.7f) ? -1 : 0;
	}

	/**
	 * Publishes this frame's ground/wall contacts on the sprite and fires
	 * land / wallhit on the transitions (first touch, or flipping walls).
	 */
	private static void finishContacts(Sprite s, boolean wasOnGround, boolean grounded, Sprite groundedOn,
									   int wasWall, int wall, Sprite wallOn)
	{
		s.onGround = grounded;
		s.groundSprite = grounded ? groundedOn : null;
		s.wallSide = wall;
		s.wallSprite = (wall != 0) ? wallOn : null;
		float slide = s.wallSlideSpeed;
		if (wall != 0 && slide > 0f && s.velocityY > slide) {
			s.velocityY = slide; // wall slide: cling and drift down slowly
		}
		Sprite.SpriteEventListener listener = s.eventListener;
		if (listener == null) {
			return;
		}
		if (grounded && !wasOnGround) {
			listener.onLand(s, groundedOn);
		}
		if (wall != 0 && wall != wasWall) {
			listener.onWallHit(s, wallOn, wall);
		}
	}

	/**
	 * Circle mover vs tile cells: closest-point normal like a rect solid,
	 * except that a normal component pointing into a solid neighbor is
	 * dropped — the seam between two floor tiles is not a corner to bounce
	 * off. Returns CONTACT_* bits: came to rest on a tile, pushed off a
	 * wall on the left/right. GL thread.
	 */
	private int resolveTileCircle(Sprite s, List<TileLayer> layers, Set<String> groups, float r)
	{
		int contact = 0;
		for (TileLayer layer : layers) {
			if (!layer.blocks(groups)) {
				continue;
			}
			float tw = layer.cellWidth();
			float th = layer.cellHeight();
			if (tw <= 0f || th <= 0f) {
				continue;
			}
			float e = Math.max(s.restitution, layer.restitution);
			s.hitCenter(centerA);
			float cx = centerA[0];
			float cy = centerA[1];
			boolean wrapsLayer = wrapsTileLayer(s, layer);
			int c0 = (int) Math.floor((cx - r - layer.x) / tw);
			int c1 = (int) Math.floor((cx + r - layer.x) / tw);
			if (!wrapsLayer) {
				c0 = Math.max(0, c0);
				c1 = Math.min(layer.cols() - 1, c1);
			}
			int r0 = Math.max(0, (int) Math.floor((cy - r - layer.y) / th));
			int r1 = Math.min(layer.rows() - 1, (int) Math.floor((cy + r - layer.y) / th));
			for (int row = r0; row <= r1; row++) {
				for (int col = c0; col <= c1; col++) {
					byte flag = tileFlag(layer, col, row, wrapsLayer);
					if (flag == 0) {
						continue;
					}
					float bx0 = layer.x + col * tw;
					float by0 = layer.y + row * th;
					float bx1 = bx0 + tw;
					float by1 = by0 + th;
					float closestX = Math.min(Math.max(cx, bx0), bx1);
					float closestY = Math.min(Math.max(cy, by0), by1);
					float dx = cx - closestX;
					float dy = cy - closestY;
					float d2 = dx * dx + dy * dy;
					if (d2 >= r * r) {
						continue;
					}
					float nx, ny, penetration;
					if (d2 > 1e-6f) {
						float d = (float) Math.sqrt(d2);
						nx = dx / d;
						ny = dy / d;
						penetration = r - d;
					} else {
						// center inside the cell — out through the nearest face
						float toLeft = cx - bx0;
						float toRight = bx1 - cx;
						float toTop = cy - by0;
						float toBottom = by1 - cy;
						float min = Math.min(Math.min(toLeft, toRight), Math.min(toTop, toBottom));
						nx = (min == toLeft) ? -1f : (min == toRight) ? 1f : 0f;
						ny = (nx != 0f) ? 0f : (min == toTop) ? -1f : 1f;
						penetration = min + r;
					}
					// Drop the part of the normal that points into a solid
					// neighbor; what remains is the real face, so measure the
					// overlap against that face instead of the corner
					boolean cutX = (nx < 0f && tileSolid(layer, col - 1, row, wrapsLayer)) || (nx > 0f && tileSolid(layer, col + 1, row, wrapsLayer));
					boolean cutY = (ny < 0f && tileSolid(layer, col, row - 1, wrapsLayer)) || (ny > 0f && tileSolid(layer, col, row + 1, wrapsLayer));
					if (cutX && cutY) {
						continue;
					}
					if (cutX && ny != 0f) {
						ny = (ny < 0f) ? -1f : 1f;
						nx = 0f;
						penetration = r - ((ny < 0f) ? (by0 - cy) : (cy - by1));
					} else if (cutY && nx != 0f) {
						nx = (nx < 0f) ? -1f : 1f;
						ny = 0f;
						penetration = r - ((nx < 0f) ? (bx0 - cx) : (cx - bx1));
					} else if (cutX || cutY) {
						continue; // the only component pointed into the block
					}
					if (penetration <= 0f) {
						continue;
					}
					if ((flag & FLAG_SOLID_MASK) == 0 && (ny > -0.7f || s.velocityY < 0f)) {
						continue; // one-way: balls only land on the top face
					}
					if (penetration > SLOP) {
						s.x += nx * penetration;
						s.y += ny * penetration;
					}
					if (nx < -0.7f) {
						contact |= CONTACT_WALL_RIGHT;
					} else if (nx > 0.7f) {
						contact |= CONTACT_WALL_LEFT;
					}
					float vn = s.velocityX * nx + s.velocityY * ny;
					if (vn < 0f) {
						float bounce = -vn * e;
						if (e > 0f && bounce > 40f) {
							s.velocityX -= (1f + e) * vn * nx;
							s.velocityY -= (1f + e) * vn * ny;
						} else {
							s.velocityX -= vn * nx;
							s.velocityY -= vn * ny;
							if (ny < -0.7f) {
								contact |= CONTACT_GROUND;
							}
						}
					}
					s.hitCenter(centerA); // position changed — refresh for the next cell
					cx = centerA[0];
					cy = centerA[1];
				}
			}
		}
		return contact;
	}

	/**
	 * Swept blocking against tile cells: the earliest real face the
	 * mover's Minkowski box crosses this frame, or MAX_VALUE. A face shared
	 * with a solid neighbor is skipped like in the static resolver, so a
	 * fast slide along a floor never trips on the seams. GL thread.
	 */
	private float sweepAgainstTiles(Sprite s, List<TileLayer> layers, Set<String> groups,
									float cx, float cy, float dx, float dy, float hw, float hh)
	{
		float earliest = Float.MAX_VALUE;
		float minX = Math.min(cx, cx + dx) - hw;
		float maxX = Math.max(cx, cx + dx) + hw;
		float minY = Math.min(cy, cy + dy) - hh;
		float maxY = Math.max(cy, cy + dy) + hh;
		for (TileLayer layer : layers) {
			if (!layer.blocks(groups)) {
				continue;
			}
			float tw = layer.cellWidth();
			float th = layer.cellHeight();
			if (tw <= 0f || th <= 0f) {
				continue;
			}
			boolean wrapsLayer = wrapsTileLayer(s, layer);
			int c0 = (int) Math.floor((minX - layer.x) / tw);
			int c1 = (int) Math.floor((maxX - layer.x) / tw);
			if (!wrapsLayer) {
				c0 = Math.max(0, c0);
				c1 = Math.min(layer.cols() - 1, c1);
			}
			int r0 = Math.max(0, (int) Math.floor((minY - layer.y) / th));
			int r1 = Math.min(layer.rows() - 1, (int) Math.floor((maxY - layer.y) / th));
			for (int row = r0; row <= r1; row++) {
				for (int col = c0; col <= c1; col++) {
					byte flag = tileFlag(layer, col, row, wrapsLayer);
					if (flag == 0) {
						continue;
					}
					float bx0 = layer.x + col * tw;
					float by0 = layer.y + row * th;
					if (!sweptHit(cx, cy, dx, dy, bx0 - hw, by0 - hh, bx0 + tw + hw, by0 + th + hh)) {
						continue;
					}
					float t = sweptResult[0];
					if (t <= 0f || t >= earliest) {
						continue; // already touching, or a later face than one found
					}
					boolean onX = sweptResult[1] == 0f;
					if ((flag & FLAG_SOLID_MASK) == 0) {
						if (onX || dy <= 0f || s.velocityY < 0f) {
							continue; // one-way: only a fall onto the top face counts
						}
					} else if (onX) {
						if (dx > 0f ? tileSolid(layer, col - 1, row, wrapsLayer) : tileSolid(layer, col + 1, row, wrapsLayer)) {
							continue; // an internal seam, not a wall
						}
					} else if (dy > 0f ? tileSolid(layer, col, row - 1, wrapsLayer) : tileSolid(layer, col, row + 1, wrapsLayer)) {
						continue;
					}
					earliest = t;
				}
			}
		}
		return earliest;
	}

	/**
	 * AABB overlap test between sprites that declare `collidesWith` groups
	 * and visible sprites carrying a matching `collisionGroup`. Fires the
	 * collision callback once per overlap-enter and the collision-end
	 * callback once per separation (also when the contact partner is
	 * hidden, removed from the scene, or stops matching the groups) —
	 * the enter/exit contact lifecycle of Unity/Godot triggers, minus a
	 * per-frame "stay" that would need bridge traffic.
	 */
	private void checkCollisions(List<Sprite> list)
	{
		boolean indexed = false;
		for (Sprite s : list) {
			Set<String> groups = s.collidesWith;
			if (groups == null || groups.isEmpty() || !s.visible) {
				// hidden or de-configured mid-contact: everything separates
				endAllCollisions(s);
				continue;
			}
			// Attachments and wrapping can teleport sprites after resolution.
			// Reindex only when a visible sprite actually needs a contact query.
			if (!indexed) {
				broadphase.rebuild(tagged, worldWrapWidth());
				indexed = true;
			}
			List<Sprite> near = s.swept ? broadphase.querySwept(s) : broadphase.queryShape(s);
			for (int i = 0, n = near.size(); i < n; i++) {
				Sprite other = near.get(i);
				String group = other.collisionGroup;
				if (other == s || group == null || !other.visible || !groups.contains(group)) {
					continue;
				}
				if (pairOverlaps(s, other)) {
					if (s.colliding.add(other)) {
						Sprite.SpriteEventListener listener = s.eventListener;
						if (listener != null) {
							listener.onCollision(s, other);
						}
					}
				} else if (s.colliding.remove(other)) {
					fireCollisionEnd(s, other);
				}
			}
			// Contacts the loop above can no longer see: partner left the
			// scene, went invisible, the group filter changed, or it moved
			// out of the broadphase neighborhood (not stamped by the query
			// above — then it cannot overlap, the exact test is the net).
			if (!s.colliding.isEmpty()) {
				int stamp = broadphase.stamp();
				Iterator<Sprite> it = s.colliding.iterator();
				while (it.hasNext()) {
					Sprite other = it.next();
					String group = other.collisionGroup;
					if (other.scene != this || !other.visible
							|| group == null || !groups.contains(group)
							|| (other.broadphaseStamp != stamp && !pairOverlaps(s, other))) {
						it.remove();
						fireCollisionEnd(s, other);
					}
				}
			}
		}
	}

	/** Separates every tracked contact of a sprite (hidden/de-configured). */
	/** Exact overlap test for a collidesWith pair, swept when s is swept. */
	private boolean pairOverlaps(Sprite s, Sprite other)
	{
		float otherOffsetX = periodicOffsetX(s, other);
		return shapesOverlap(s, other, otherOffsetX)
			|| (s.swept && sweptShapesOverlap(s, other, otherOffsetX));
	}

	private void endAllCollisions(Sprite s)
	{
		if (s.colliding.isEmpty()) {
			return;
		}
		Iterator<Sprite> it = s.colliding.iterator();
		while (it.hasNext()) {
			Sprite other = it.next();
			it.remove();
			fireCollisionEnd(s, other);
		}
	}

	private static void fireCollisionEnd(Sprite s, Sprite other)
	{
		Sprite.SpriteEventListener listener = s.eventListener;
		if (listener != null) {
			listener.onCollisionEnd(s, other);
		}
	}

	/** Topmost sprite under the point (front to back), or null. */
	public Sprite hitTest(float x, float y)
	{
		return hitTest(x, y, worldToScreenX(x), worldToScreenY(y));
	}

	/** A pointer already has surface coordinates. Never reconstruct them from a moving camera. */
	Sprite hitTest(float x, float y, float surfaceX, float surfaceY)
	{
		List<Sprite> list = orderedSnapshot();
		for (int i = list.size() - 1; i >= 0; i--) {
			Sprite s = list.get(i);
			if (s.screenFixed) {
				if (s.hitTestPoint(surfaceX, surfaceY)) return s;
				continue;
			}
			float hitX = (worldWrapXEnabled && s.wrapWorldX) ? nearestWorldX(x, s.x) : x;
			if (s.hitTestPoint(hitX, y)) {
				return s;
			}
		}
		return null;
	}
}
