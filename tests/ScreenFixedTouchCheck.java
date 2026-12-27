package ti.game.engine;

import android.content.Context;
import android.view.MotionEvent;

/** Run on the Android main thread. Events go directly to an isolated controller. */
public final class ScreenFixedTouchCheck
{
	private static class MovingScene extends Scene
	{
		@Override
		public float screenToWorldX(float x)
		{
			float world = super.screenToWorldX(x);
			cameraX += 240; // camera advances before the hit test
			return world;
		}
	}

	private static void send(TouchController controller, int action, long time, float x, float y)
	{
		MotionEvent event = MotionEvent.obtain(100, time, action, x, y, 0);
		try {
			controller.onTouch(null, event);
		} finally {
			event.recycle();
		}
	}

	public static void run(Context context)
	{
		Scene scene = new MovingScene();
		TouchController input = new TouchController(context, scene, null);
		Sprite sprite = new Sprite();
		sprite.width = sprite.height = 80;
		sprite.x = 100;
		sprite.y = 150;
		sprite.screenFixed = sprite.draggable = true;
		scene.add(sprite);
		send(input, MotionEvent.ACTION_DOWN, 100, 114, 126); // offset (+14, -24)
		scene.cameraScale = 2;
		send(input, MotionEvent.ACTION_MOVE, 120, 116, 126);
		if (sprite.dragged) throw new AssertionError("camera started a drag");
		send(input, MotionEvent.ACTION_MOVE, 140, 194, 146);
		if (!sprite.dragged || sprite.x != 180 || sprite.y != 170) {
			throw new AssertionError("lost the grab point after zooming in");
		}
		scene.cameraY += 120;
		scene.cameraScale = 0.5f;
		send(input, MotionEvent.ACTION_MOVE, 160, 88, 162);
		if (sprite.x != 74 || sprite.y != 186) {
			throw new AssertionError("lost the grab point after zooming out");
		}
		send(input, MotionEvent.ACTION_UP, 180, 88, 162);
		if (sprite.dragged) throw new AssertionError("still dragging");
	}
}
