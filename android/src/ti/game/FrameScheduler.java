package ti.game;

import android.opengl.GLSurfaceView;
import android.view.Choreographer;

import ti.game.engine.SceneRenderer;

/** Request one GL frame after Android has delivered input for this display tick.
 * Running the GL thread continuously can queue several old poses ahead of a drag.
 */
final class FrameScheduler implements Choreographer.FrameCallback
{
	private final Choreographer clock = Choreographer.getInstance();
	private final GLSurfaceView surface;
	private final SceneRenderer renderer;
	private boolean attached;
	private boolean paused;
	private int lastFps;
	private long nextFrame;

	FrameScheduler(GLSurfaceView surface, SceneRenderer renderer)
	{
		this.surface = surface;
		this.renderer = renderer;
	}

	synchronized void setAttached(boolean value)
	{
		attached = value;
		reschedule();
	}

	// GameView.pause/resume may also be called from the JS thread.
	synchronized void setPaused(boolean value)
	{
		paused = value;
		reschedule();
	}

	private void reschedule()
	{
		clock.removeFrameCallback(this);
		nextFrame = 0;
		if (attached && !paused) {
			clock.postFrameCallback(this);
		}
	}

	@Override
	public synchronized void doFrame(long now)
	{
		if (!attached || paused) {
			return;
		}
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
			if (nextFrame == 0 || now - nextFrame >= period) {
				nextFrame = now;
			}
			nextFrame += period;
		}
		surface.requestRender();
	}
}
