package ti.game.engine;

import android.opengl.EGL14;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
import android.opengl.EGLSurface;
import android.opengl.GLES20;
import android.opengl.GLSurfaceView;
import android.opengl.Matrix;

import java.util.ArrayList;
import java.util.List;

import javax.microedition.khronos.egl.EGLConfig;
import javax.microedition.khronos.opengles.GL10;

import org.appcelerator.kroll.KrollDict;
import org.appcelerator.kroll.KrollProxy;

/**
 * The native game loop. Runs on the GLSurfaceView's render thread
 * once per requested frame: computes delta time, ticks the scene (animations,
 * tweens), lazily uploads textures, then batches all sprites.
 *
 * Projection is orthographic with top-left origin, y-down, in surface
 * pixels — matching touch coordinates 1:1.
 */
public class SceneRenderer implements GLSurfaceView.Renderer
{
	private final Scene scene;
	private final KrollProxy viewProxy; // fires 'resize', 'performance'
	private final SpriteBatch batch = new SpriteBatch();
	private final TextureManager textures = new TextureManager();
	private PostEffect lightMask;
	private final PostEffect postEffect = new PostEffect();
	private final ScreenOverlay overlay = new ScreenOverlay();
	private final FrameStats stats; // scene.stats — the proxy toggles it
	private final float[] projection = new float[16];
	private final float[] screenProjection = new float[16]; // screenFixed sprites

	// Android's NATIVE_WINDOW_TIMESTAMP_AUTO restores automatic timestamps
	// on a surface that previously received an explicit presentation time.
	private static final long AUTO_TIMESTAMP = Long.MIN_VALUE;
	private boolean dragTimestamp;
	private EGLDisplay display;
	private EGLSurface surface;
	private volatile long frameTimeNanos;
	private long lastFrameNanos = 0;
	private float effectTime = 0f; // drives the glitch animation
	private boolean wasMeasuring = false;
	private volatile int surfaceWidth = 0;
	private volatile int surfaceHeight = 0;
	private volatile int maxFps = 0; // 0 = display refresh rate
	private volatile float displayRefreshRate = 0f; // 0 = unknown, assume 60
	private volatile float screenScale = 1f; // display density: HUD sizing

	public SceneRenderer(Scene scene, KrollProxy viewProxy)
	{
		this.scene = scene;
		this.viewProxy = viewProxy;
		this.stats = scene.stats;
	}

	public int surfaceWidth()
	{
		return surfaceWidth;
	}

	public int surfaceHeight()
	{
		return surfaceHeight;
	}

	/** Frame rate cap (e.g. 60 on a 120 Hz display); 0 = display refresh rate. */
	public void setMaxFps(int fps)
	{
		maxFps = Math.max(0, fps);
	}

	public int getMaxFps()
	{
		return maxFps;
	}

	/** Choreographer thread. Multiple pending requests collapse to the latest display tick. */
	public void setFrameTimeNanos(long time)
	{
		frameTimeNanos = time;
	}

	/** Called only while the GL thread is paused. */
	public void resetClock()
	{
		frameTimeNanos = 0;
		lastFrameNanos = 0;
		stats.reset();
	}

	/** Display refresh rate in Hz — the baseline the dropped-frame count is
	 *  measured against. Pushed from the UI thread; Display.getRefreshRate
	 *  can't be called from the GL thread. */
	public void setDisplayRefreshRate(float hz)
	{
		displayRefreshRate = hz;
	}

	/** Display density, so the HUD reads the same size on a 1x tablet and a
	 *  3x phone (the surface is in real pixels, not dp). */
	public void setScreenScale(float scale)
	{
		screenScale = Math.max(0.5f, scale);
	}


	@Override
	public void onSurfaceCreated(GL10 unused, EGLConfig config)
	{
		// A new context means every texture and shader is gone
		textures.invalidateAll();
		batch.createGLResources();
		lightMask = new PostEffect();
		postEffect.createGLResources();
		lastFrameNanos = 0;
		stats.reset();
	}

	@Override
	public void onSurfaceChanged(GL10 unused, int width, int height)
	{
		display = EGL14.eglGetCurrentDisplay();
		String extensions = EGL14.eglQueryString(display, EGL14.EGL_EXTENSIONS);
		surface = extensions != null && extensions.contains("EGL_ANDROID_presentation_time")
			? EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW) : null;
		surfaceWidth = width;
		surfaceHeight = height;
		scene.worldWidth = width;
		scene.worldHeight = height;
		GLES20.glViewport(0, 0, width, height);
		Matrix.orthoM(projection, 0, 0f, width, height, 0f, -1f, 1f);
		overlay.surfaceChanged(width, height);

		// The real scene coordinate space — build/relayout levels on this,
		// not on the display size (which includes system bars)
		if (viewProxy != null && viewProxy.hasListeners("resize")) {
			KrollDict data = new KrollDict();
			data.put("width", width);
			data.put("height", height);
			viewProxy.fireEvent("resize", data);
		}
	}

	// Reused on the render thread. Indices refer only to this frame's sorted
	// snapshot. No sprite or texture survives here after it leaves the scene.
	private static final class Projection
	{
		int index;
		float x, y, width, height, opacity;
	}
	private final List<Projection> maskItems = new ArrayList<>();
	private final Projection scratch = new Projection();

	/**
	 * View culling: true when any part of the sprite can land inside the
	 * visible rect. The test uses a bounding circle around the drawn anchor
	 * (parallax and world wrap applied, as the batcher draws it) that
	 * reaches the farthest corner, so rotation, negative scale and anchor
	 * presets need no special case. The glow mask reaches 1.25 x glowBlur
	 * px past the quad and pixelSnap moves it by at most 1 px, both added
	 * as margin.
	 * screenFixed sprites are tested against the surface instead.
	 * Conservative by design: a false positive only costs a quad.
	 */
	private boolean project(Sprite s, float left, float top, float right, float bottom, Projection out)
	{
		out.opacity = 0f; // A hit in the previous frame must not survive culling.
		if (!s.visible) return false;
		float opacity = s.effectiveOpacity();
		if (!(opacity > 0f)) return false;
		float w = s.drawWidth(), h = s.drawHeight();
		float rx = Math.max(s.anchorX, 1f - s.anchorX) * (w * Math.abs(s.scaleX));
		float ry = Math.max(s.anchorY, 1f - s.anchorY) * (h * Math.abs(s.scaleY));
		float r = (float) Math.sqrt(rx * rx + ry * ry) + Math.max(0f, s.glowBlur) * 1.5f + 1f;
		if (s.screenFixed) {
			left = 0f;
			top = 0f;
			right = surfaceWidth;
			bottom = surfaceHeight;
		}
		float x = batch.parallaxX(s);
		float y = batch.parallaxY(s);
		if (!(x + r >= left && x - r <= right && y + r >= top && y - r <= bottom)) return false;
		out.x = x;
		out.y = y;
		out.width = w;
		out.height = h;
		out.opacity = opacity;
		return true;
	}

	private void drawProjected(Sprite s, Projection p)
	{
		batch.draw(s, p.x, p.y, p.width, p.height, p.opacity);
	}

	private static boolean isLightSource(int mode)
	{
		return mode == SpriteBatch.BLEND_LIGHT || mode == SpriteBatch.BLEND_LIGHT_ACCENT;
	}

	@Override
	public void onDrawFrame(GL10 unused)
	{
		long now = System.nanoTime();
		// Only the display tick advances simulation. A late GL wakeup
		// must not speed up this frame and slow down the next one.
		long frameTime = Math.max(lastFrameNanos, frameTimeNanos);
		long intervalNanos = lastFrameNanos == 0 ? 0L : frameTime - lastFrameNanos;
		float dt = intervalNanos / 1_000_000_000f;
		lastFrameNanos = frameTime;
		// Clamp so a paused/debugged app doesn't fast-forward animations
		if (dt > 0.1f) {
			dt = 0.1f;
		}

		// One volatile read decides whether this frame is measured at all.
		// Everything below that reads a clock sits behind it.
		final boolean measuring = stats.enabled;
		if (!measuring && wasMeasuring) {
			stats.reset();
		}
		wasMeasuring = measuring;

		long phaseStart = measuring ? System.nanoTime() : 0L;
		scene.update(dt);
		if (measuring) {
			stats.updateMs = (System.nanoTime() - phaseStart) / 1_000_000.0;
		}
		// Wrapped: the glitch shader multiplies uTime by 40, and an unbounded
		// accumulator loses its sub-frame resolution within minutes (goes
		// NaN after ~27 min on fp16 GPUs). 60 s is a whole number of every
		// period the shader uses, so the wrap itself is invisible.
		effectTime = (effectTime + dt) % 60f;

		// Glow masks requested last frame are blurred offscreen now, before
		// any framebuffer of this frame is bound
		batch.buildGlowMasks();

		// Camera effect: render the whole scene into an offscreen texture,
		// then draw it to the screen through the effect shader at the end
		int effectMode = scene.cameraEffect;
		boolean effectActive = (effectMode != PostEffect.NONE)
			&& postEffect.begin(surfaceWidth, surfaceHeight);

		// Projection follows the camera (position, zoom, shake) — sprites
		// live in world coordinates
		float scale = Math.max(0.0001f, scene.cameraScale);
		float left = scene.viewOriginX() + scene.shakeOffsetX;
		float top = scene.viewOriginY() + scene.shakeOffsetY;
		float visibleW = surfaceWidth / scale;
		float visibleH = surfaceHeight / scale;
		Matrix.orthoM(projection, 0, left, left + visibleW, top + visibleH, top, -1f, 1f);
		Matrix.orthoM(screenProjection, 0, 0f, surfaceWidth, surfaceHeight, 0f, -1f, 1f);

		GLES20.glClearColor(scene.bgRed, scene.bgGreen, scene.bgBlue, scene.bgAlpha);
		GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);

		List<Sprite> sprites = scene.snapshot();
		List<ParticleEmitter> emitters = scene.emittersSnapshot();
		List<Rope> ropes = scene.ropesSnapshot();
		List<TileLayer> layers = scene.tileLayersSnapshot();
		float right = left + visibleW;
		float bottom = top + visibleH;

		// Sheets unloaded from JS free their texture here, on the GL thread
		textures.deleteDisposed();

		// Lazy texture upload happens here, on the GL thread
		if (measuring) {
			phaseStart = System.nanoTime();
		}
		// The previous pass may have drawn the HUD. Set this camera before
		// projecting any lights, including wrapped and parallax sprites.
		float travelX = scene.cameraX + scene.shakeOffsetX;
		float travelY = scene.cameraY + scene.shakeOffsetY;
		batch.setCameraTravel(travelX, travelY);
		batch.setWorldWrapX(scene.worldWrapXEnabled, scene.worldWrapMinX,
			scene.worldWrapMaxX, left + visibleW * 0.5f);
		boolean hasLight = false;
		int maskCount = 0;
		for (int i = 0, n = sprites.size(); i < n; i++) {
			Sprite s = sprites.get(i);
			ensureSheetLoaded(s.sheet);
			int mode = s.blendMode;
			boolean light = isLightSource(mode);
			if (!light && mode != SpriteBatch.BLEND_LIT_COVER) continue;
			if (maskCount == maskItems.size()) maskItems.add(new Projection());
			Projection item = maskItems.get(maskCount++);
			item.index = i;
			if (project(s, left, top, right, bottom, item) && light) hasLight = true;
		}
		for (ParticleEmitter e : emitters) {
			ensureSheetLoaded(e.sheet);
		}
		for (Rope rope : ropes) {
			ensureSheetLoaded(rope.sheet);
		}
		for (TileLayer layer : layers) {
			ensureSheetLoaded(layer.sheet);
		}
		if (measuring) {
			stats.texturePrepareMs = (System.nanoTime() - phaseStart) / 1_000_000.0;
			phaseStart = System.nanoTime();
		}

		int maskCalls = 0, maskSwitches = 0;
		int mw = (surfaceWidth + 3) / 4, mh = (surfaceHeight + 3) / 4;
		batch.setLightMask(0, 0, 0);
		if (hasLight && lightMask.begin(mw, mh)) {
			GLES20.glViewport(0, 0, mw, mh);
			GLES20.glClearColor(0, 0, 0, 0);
			GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
			batch.begin(projection, screenProjection, left, top, scale, travelX, travelY);
			batch.maskPass = true;
			for (int i = 0; i < maskCount; i++) {
				Projection item = maskItems.get(i);
				if (item.opacity > 0f) drawProjected(sprites.get(item.index), item);
			}
			batch.end();
			batch.maskPass = false;
			maskCalls = batch.drawCalls;
			maskSwitches = batch.textureSwitches;
			int texture = lightMask.endCapture();
			GLES20.glViewport(0, 0, surfaceWidth, surfaceHeight);
			batch.setLightMask(texture, surfaceWidth, surfaceHeight);
		}
		batch.begin(projection, screenProjection, left, top, scale, travelX, travelY);
		// Skid marks slot between background (zIndex <= 0, e.g. the track)
		// and foreground sprites (the car), so they overlay the road but
		// stay under whatever drives across them. Emitters merge into the
		// sprite pass by zIndex; on equal zIndex, particles draw on top.
		// Tile layers merge the same way but draw UNDER sprites of equal
		// zIndex — a floor is the backdrop of whatever stands on it.
		boolean trailDrawn = false;
		int nextEmitter = 0;
		int nextRope = 0;
		int nextLayer = 0;
		int visibleSprites = 0;
		boolean dragging = false;
		int slot = 0;
		for (int i = 0, n = sprites.size(); i < n; i++) {
			Sprite s = sprites.get(i);
			while (nextLayer < layers.size() && layers.get(nextLayer).zIndex <= s.zIndex) {
				layers.get(nextLayer++).draw(batch, left, top, right, bottom);
			}
			if (!trailDrawn && s.zIndex > 0) {
				drawSkidTrail(left, top, right, bottom);
				trailDrawn = true;
			}
			while (nextEmitter < emitters.size() && emitters.get(nextEmitter).zIndex < s.zIndex) {
				emitters.get(nextEmitter++).draw(batch);
			}
			while (nextRope < ropes.size() && ropes.get(nextRope).zIndex < s.zIndex) {
				ropes.get(nextRope++).draw(batch);
			}
			Projection item = scratch;
			if (slot < maskCount && maskItems.get(slot).index == i) {
				item = maskItems.get(slot++);
			} else {
				project(s, left, top, right, bottom, item);
			}
			if (item.opacity > 0f) {
				drawProjected(s, item);
				visibleSprites++;
				dragging |= s.dragged;
			}
		}
		if (!trailDrawn) {
			drawSkidTrail(left, top, right, bottom);
		}
		while (nextEmitter < emitters.size()) {
			emitters.get(nextEmitter++).draw(batch);
		}
		while (nextLayer < layers.size()) {
			layers.get(nextLayer++).draw(batch, left, top, right, bottom);
		}
		while (nextRope < ropes.size()) {
			ropes.get(nextRope++).draw(batch);
		}
		boolean debugAll = scene.debugAll;
		for (TileLayer layer : layers) {
			if (debugAll || layer.debug) {
				layer.drawDebug(batch, textures.whiteTexture(), left, top, right, bottom);
			}
		}
		for (Sprite s : sprites) {
			if (debugAll || s.debug) {
				drawDebugOverlay(s);
			}
		}
		batch.end();

		// Counters have to be read here, before the screen-space pass calls
		// begin() again and resets them — otherwise the HUD would be
		// reporting its own cost back to itself.
		if (measuring) {
			stats.batchMs = (System.nanoTime() - phaseStart) / 1_000_000.0;
			stats.drawCalls = maskCalls + batch.drawCalls + (effectActive ? 1 : 0);
			stats.textureSwitches = maskSwitches + batch.textureSwitches;
			stats.sprites = sprites.size();
			stats.visibleSprites = visibleSprites;
			stats.emitters = emitters.size();
			int particles = 0;
			for (ParticleEmitter e : emitters) {
				particles += e.getActiveParticleCount();
			}
			stats.particles = particles;
		}

		if (effectActive) {
			postEffect.finish(effectMode,
				scene.effectTintR, scene.effectTintG, scene.effectTintB,
				scene.effectIntensity, effectTime);
		}

		// Screen-space pass, last of all: drawn any earlier, the glitch
		// shader would smear exactly the numbers the HUD exists to show.
		// A second begin() only re-uploads the projection uniform and
		// re-enables blending — the batcher needs no other state.
		DebugHud hud = scene.hud;
		if (hud.enabled) {
			// The HUD's own font if it was given one, else the scene's
			// built-in pixel font — the same instance createText() falls
			// back to, so there is only ever one copy of that texture.
			BitmapFont hudFont = (hud.font != null) ? hud.font : scene.defaultFont();
			ensureSheetLoaded(hudFont.sheet);
			// Screen space ignores camera travel, so the parallax terms are 0.
			batch.begin(projection, screenProjection, left, top, scale, 0f, 0f);
			batch.setScreenSpace(true);
			hud.draw(batch, textures.whiteTexture(), hudFont, surfaceWidth, surfaceHeight, screenScale);
			batch.end();
		}

		// Prefer the latest pose during a drag. Otherwise let Android pace
		// the queue so that a late frame does not displace its predecessor.
		if (surface != null && (dragging || dragTimestamp)) {
			long timestamp = dragging ? now : AUTO_TIMESTAMP;
			if (EGLExt.eglPresentationTimeANDROID(display, surface, timestamp)) {
				dragTimestamp = dragging;
			}
		}

		if (measuring) {
			long frameEnd = System.nanoTime();
			stats.addFrame((frameEnd - now) / 1_000_000.0, frameEnd, intervalNanos, targetFrameNanos());
			if (stats.windowClosed(frameEnd)) {
				FrameStats.Snapshot snapshot = stats.closeWindow(frameEnd);
				hud.update(snapshot);
				firePerformance(snapshot);
			}
		}
	}

	/** A requested cap above the panel rate cannot create extra refreshes. */
	private long targetFrameNanos()
	{
		int fps = maxFps;
		float hz = displayRefreshRate;
		if (fps > 0 && (hz <= 1f || fps < hz)) {
			return 1_000_000_000L / fps;
		}
		return (hz > 1f) ? (long) (1_000_000_000f / hz) : 1_000_000_000L / 60L;
	}

	/**
	 * At most one event per second, and only while JS is listening.
	 * averagePresentMs and presentFailures are iOS-only: GLSurfaceView
	 * swaps buffers on its own thread after onDrawFrame returns, so there
	 * is nothing here to time. The keys are left out rather than sent as
	 * zero — undefined is how JS says "not on this platform".
	 */
	private void firePerformance(FrameStats.Snapshot s)
	{
		if (viewProxy == null || !viewProxy.hasListeners("performance")) {
			return;
		}
		KrollDict data = new KrollDict();
		data.put("fps", s.fps);
		data.put("averageCpuMs", s.averageCpuMs);
		data.put("p95CpuMs", s.p95CpuMs);
		data.put("maxCpuMs", s.maxCpuMs);
		data.put("averageUpdateMs", s.averageUpdateMs);
		data.put("averageTexturePrepareMs", s.averageTexturePrepareMs);
		data.put("averageBatchMs", s.averageBatchMs);
		data.put("droppedFrames", s.droppedFrames);
		data.put("sprites", s.sprites);
		data.put("visibleSprites", s.visibleSprites);
		data.put("emitters", s.emitters);
		data.put("particles", s.particles);
		data.put("drawCalls", s.drawCalls);
		data.put("textureSwitches", s.textureSwitches);
		data.put("surfaceWidth", surfaceWidth);
		data.put("surfaceHeight", surfaceHeight);
		viewProxy.fireEvent("performance", data);
	}

	private void ensureSheetLoaded(SpriteSheet sheet)
	{
		if (sheet != null && !sheet.isReady()) {
			// Tracked as soon as a texture exists — a sheet that uploaded
			// but ended with zero frames (broken atlas) must still be
			// deleted on unload and invalidated on context loss
			if (sheet.ensureLoaded(textures)) {
				textures.track(sheet);
			}
		}
	}

	private void drawSkidTrail(float left, float top, float right, float bottom)
	{
		if (!scene.skidTrail.isEmpty()) {
			batch.setScreenSpace(false);
			scene.skidTrail.draw(batch, textures.whiteTexture(), left, top, right, bottom);
		}
	}

	private final float[] debugAabb = new float[4];
	private final float[] debugCenter = new float[2];
	private final float[] debugBox = new float[5];
	private final float[] debugCorners = new float[8];
	private final float[] debugCornerX = new float[4];
	private final float[] debugCornerY = new float[4];

	/**
	 * Debug visualization: green = collision AABB (with hitboxScale and the
	 * per-axis corrections),
	 * blue = sprite/touch bounds (rotated), orange dot = anchor point.
	 * Drawn after all sprites so overlays sit on top.
	 */
	private void drawDebugOverlay(Sprite s)
	{
		batch.setScreenSpace(s.screenFixed); // overlay in the sprite's own space
		int white = textures.whiteTexture();
		float t = 1.5f; // half line thickness
		// Parallax sprites render shifted — shift the overlay with the art
		float ox = batch.parallaxX(s) - s.x;
		float oy = batch.parallaxY(s) - s.y;

		// Collision shape — green (AABB, or circle for circleHitbox)
		if (s.circleHitbox) {
			s.hitCenter(debugCenter);
			debugCenter[0] += ox;
			debugCenter[1] += oy;
			float r = s.hitRadius();
			int segments = 20;
			for (int i = 0; i < segments; i++) {
				double a0 = 2.0 * Math.PI * i / segments;
				double a1 = 2.0 * Math.PI * (i + 1) / segments;
				batch.drawLine(white,
					debugCenter[0] + r * (float) Math.cos(a0), debugCenter[1] + r * (float) Math.sin(a0),
					debugCenter[0] + r * (float) Math.cos(a1), debugCenter[1] + r * (float) Math.sin(a1),
					t, 0.2f, 1f, 0.4f, 0.9f);
			}
		} else if (s.obbHitbox) {
			// The collision rect as it really sits: turned with the sprite,
			// so the green shape and the blue bounds agree instead of the
			// green one being an oversized square around the art
			s.hitBox(debugBox);
			float bc = (float) Math.cos(debugBox[4]);
			float bs = (float) Math.sin(debugBox[4]);
			float hx = debugBox[2];
			float hy = debugBox[3];
			for (int i = 0; i < 4; i++) {
				float lx = ((i == 0 || i == 3) ? -hx : hx);
				float ly = ((i < 2) ? -hy : hy);
				debugCorners[i * 2] = debugBox[0] + ox + lx * bc - ly * bs;
				debugCorners[i * 2 + 1] = debugBox[1] + oy + lx * bs + ly * bc;
			}
			for (int i = 0; i < 4; i++) {
				int j = (i + 1) % 4;
				batch.drawLine(white,
					debugCorners[i * 2], debugCorners[i * 2 + 1],
					debugCorners[j * 2], debugCorners[j * 2 + 1],
					t, 0.2f, 1f, 0.4f, 0.9f);
			}
		} else {
			s.computeAABB(debugAabb);
			float minX = debugAabb[0] + ox, minY = debugAabb[1] + oy;
			float maxX = debugAabb[2] + ox, maxY = debugAabb[3] + oy;
			batch.drawLine(white, minX, minY, maxX, minY, t, 0.2f, 1f, 0.4f, 0.9f);
			batch.drawLine(white, maxX, minY, maxX, maxY, t, 0.2f, 1f, 0.4f, 0.9f);
			batch.drawLine(white, maxX, maxY, minX, maxY, t, 0.2f, 1f, 0.4f, 0.9f);
			batch.drawLine(white, minX, maxY, minX, minY, t, 0.2f, 1f, 0.4f, 0.9f);
		}

		// Sprite/touch bounds — blue, rotated (differs from AABB when rotated,
		// or when any of hitboxScale/hitboxScaleX/hitboxScaleY != 1)
		float w = s.drawWidth();
		float h = s.drawHeight();
		if (w > 0f && h > 0f) {
			float ax = s.anchorX * w;
			float ay = s.anchorY * h;
			double rad = Math.toRadians(s.rotation);
			float cos = (float) Math.cos(rad);
			float sin = (float) Math.sin(rad);
			float[] cx = debugCornerX;
			float[] cy = debugCornerY;
			for (int i = 0; i < 4; i++) {
				float lx = (((i & 1) == 0) ? -ax : w - ax) * s.scaleX;
				float ly = ((i < 2) ? -ay : h - ay) * s.scaleY;
				cx[i] = s.x + ox + lx * cos - ly * sin;
				cy[i] = s.y + oy + lx * sin + ly * cos;
			}
			batch.drawLine(white, cx[0], cy[0], cx[1], cy[1], t, 0.35f, 0.6f, 1f, 0.9f);
			batch.drawLine(white, cx[1], cy[1], cx[3], cy[3], t, 0.35f, 0.6f, 1f, 0.9f);
			batch.drawLine(white, cx[3], cy[3], cx[2], cy[2], t, 0.35f, 0.6f, 1f, 0.9f);
			batch.drawLine(white, cx[2], cy[2], cx[0], cy[0], t, 0.35f, 0.6f, 1f, 0.9f);
		}

		// Anchor point — orange dot
		batch.drawLine(white, s.x + ox - 3f, s.y + oy, s.x + ox + 3f, s.y + oy, 3f, 1f, 0.6f, 0f, 1f);
	}
}
