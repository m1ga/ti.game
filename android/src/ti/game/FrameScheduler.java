package ti.game;

import android.opengl.GLSurfaceView;
import android.os.Handler;
import android.os.HandlerThread;
import android.view.Choreographer;

import ti.game.engine.SceneRenderer;

/** Drive GL from display ticks even when Titanium's main thread is busy. */
final class FrameScheduler
{
	private final GLSurfaceView surface;
	private final SceneRenderer renderer;
	private Ticker ticker;
	private boolean paused;
	private boolean closed;

	FrameScheduler(GLSurfaceView surface, SceneRenderer renderer)
	{
		this.surface = surface;
		this.renderer = renderer;
	}

	synchronized void setAttached(boolean value)
	{
		if (closed || value == (ticker != null)) {
			return;
		}
		if (value) {
			ticker = new Ticker();
			ticker.setPaused(paused);
		} else {
			ticker.stop();
			ticker = null;
		}
	}

	synchronized void setPaused(boolean value)
	{
		paused = value;
		if (ticker != null) {
			ticker.setPaused(value);
		}
	}

	synchronized void close()
	{
		setAttached(false);
		closed = true;
	}

	// Each attachment owns its looper. A pending detach cannot cancel a new
	// attachment's callback, even if the old thread is still winding down.
	private final class Ticker implements Choreographer.FrameCallback
	{
		private final HandlerThread thread = new HandlerThread("TiGameVsync", android.os.Process.THREAD_PRIORITY_DISPLAY);
		private final Handler handler;
		private Choreographer clock;
		private int lastFps;
		private long previousFrame;
		private long nextFrame;

		Ticker()
		{
			thread.start();
			handler = new Handler(thread.getLooper());
		}

		void setPaused(boolean value)
		{
			handler.post(() -> {
				if (clock == null) {
					clock = Choreographer.getInstance();
				}
				clock.removeFrameCallback(this);
				nextFrame = 0;
				if (!value) {
					clock.postFrameCallback(this);
				}
			});
		}

		void stop()
		{
			setPaused(true);
			thread.quitSafely();
		}

		@Override
		public void doFrame(long now)
		{
			clock.postFrameCallback(this);
			int fps = renderer.getMaxFps();
			if (fps != lastFps) {
				lastFps = fps;
				nextFrame = 0;
			}
			if (fps > 0) {
				// Allow 1 ms of vsync jitter. Keep the deadline on its original
				// cadence for fractional ratios (e.g. 60 fps on a 90 Hz screen).
				if (now + 1_000_000L < nextFrame) {
					return;
				}
				long period = 1_000_000_000L / fps;
				// Match near-integer ratios within 0.25% of a real display interval.
				// Compare actual ticks so jitter cannot leave a permanent phase
				// error (60 fps on a 60.045 Hz panel would skip every ~22 s).
				if (nextFrame == 0 || now - nextFrame >= period || Math.abs(now - previousFrame - period) <= period / 400) {
					nextFrame = now;
				}
				nextFrame += period;
				previousFrame = now;
			}
			renderer.setFrameTimeNanos(now);
			surface.requestRender();
		}
	}
}
