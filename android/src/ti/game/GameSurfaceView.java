package ti.game;

import android.content.Context;
import android.opengl.GLSurfaceView;
import android.os.ConditionVariable;
import android.view.SurfaceHolder;

/**
 * GLSurfaceView waits on a process-wide monitor, even after onPause().
 * Another surface requesting a frame wakes every thread on that monitor.
 * Wait on a private signal instead, once Android has finished pausing.
 */
class GameSurfaceView extends GLSurfaceView
{
	private final Object lifecycle = new Object();
	private final Object gate = new Object();
	private ConditionVariable idle;
	private int pending;
	private boolean attached;
	private boolean paused;

	GameSurfaceView(Context context)
	{
		super(context);
	}

	// Android can wait for the GL thread in surface and lifecycle callbacks.
	// Release it first. Nested callbacks and queued work must all finish
	// before we put another wait at the back of the event queue.
	private void withGlThread(Runnable action)
	{
		synchronized (gate) {
			pending++;
			if (idle != null) {
				idle.open();
				idle = null;
			}
		}
		try {
			action.run();
		} finally {
			ConditionVariable next = null;
			synchronized (gate) {
				if (--pending == 0 && attached && paused) {
					// A late event from a previous pause must stay signalled.
					next = new ConditionVariable();
					idle = next;
				}
			}
			if (next != null) {
				super.queueEvent(next::block);
			}
		}
	}

	// Titanium can pause a view while the UI is attaching it. The GL thread
	// never needs this lock, even when it queues another event.
	private void changeLifecycle(Runnable action)
	{
		synchronized (lifecycle) {
			withGlThread(action);
		}
	}

	@Override
	public void onPause()
	{
		changeLifecycle(() -> {
			paused = true;
			super.onPause();
		});
	}

	@Override
	public void onResume()
	{
		changeLifecycle(() -> {
			paused = false;
			super.onResume();
		});
	}

	@Override
	protected void onAttachedToWindow()
	{
		changeLifecycle(() -> {
			super.onAttachedToWindow();
			attached = true;
			// Reattaching a SurfaceView starts a fresh GL thread.
			if (paused) {
				super.onPause();
			}
		});
	}

	@Override
	protected void onDetachedFromWindow()
	{
		changeLifecycle(() -> {
			attached = false;
			super.onDetachedFromWindow();
		});
	}

	@Override
	public void surfaceCreated(SurfaceHolder holder)
	{
		withGlThread(() -> super.surfaceCreated(holder));
	}

	@Override
	public void surfaceDestroyed(SurfaceHolder holder)
	{
		withGlThread(() -> super.surfaceDestroyed(holder));
	}

	@Override
	public void surfaceChanged(SurfaceHolder holder, int format, int width, int height)
	{
		withGlThread(() -> super.surfaceChanged(holder, format, width, height));
	}

	@Override
	public void surfaceRedrawNeededAsync(SurfaceHolder holder, Runnable finishDrawing)
	{
		synchronized (lifecycle) {
			if (!paused) {
				super.surfaceRedrawNeededAsync(holder, finishDrawing);
				return;
			}
		}
		// As in GLSurfaceView, finish the redraw request even when no
		// buffer can be submitted until resume.
		finishDrawing.run();
	}

	@Override
	public void queueEvent(Runnable event)
	{
		withGlThread(() -> super.queueEvent(event));
	}
}
