package ti.game.engine;

/** Run with assertions enabled and the Android module's classes.jar on the classpath. */
public final class SceneMotionCheck
{
	private static final class Body extends Sprite
	{
		int calls;

		@Override
		void finishDamping()
		{
			calls++;
			super.finishDamping();
		}
	}

	public static void main(String[] args)
	{
		for (boolean childFirst : new boolean[] { false, true }) {
			Scene scene = new Scene();
			Body parent = new Body(), child = new Body(), tag = new Body();
			parent.x = 30;
			parent.y = 10;
			parent.opacity = child.opacity = .5f;
			parent.linearDamping = child.linearDamping = 1;
			parent.velocityX = child.velocityY = 2;
			child.attachTarget = parent;
			child.attachOffsetX = 4;
			tag.attachTarget = child;
			tag.attachOffsetY = 7;
			parent.zIndex = childFirst ? 1 : -1;
			tag.zIndex = -parent.zIndex;
			scene.add(parent);
			scene.add(child);
			scene.add(tag);
			scene.update(1f / 60);
			assert parent.calls == 1 && child.calls == 1 && tag.calls == 1;
			assert parent.velocityX == 0 && child.velocityY == 0;
			assert child.x == parent.x + 4 && tag.x == child.x && tag.y == parent.y + 7;
			assert tag.effectiveOpacity() == .25f;

			tag.dragged = true;
			tag.x = 90;
			parent.opacity = .25f;
			scene.update(1f / 60);
			assert tag.x == 90 && tag.effectiveOpacity() == .125f;
			tag.dragged = false;
			scene.update(1f / 60);
			assert tag.x == child.x && tag.y == child.y + 7;
			assert parent.calls == 3 && child.calls == 3 && tag.calls == 3;
		}
	}
}
