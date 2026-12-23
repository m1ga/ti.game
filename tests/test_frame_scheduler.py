#!/usr/bin/env python3
"""Drive the production Android frame scheduler with deterministic display ticks."""

from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {
    'android/view/Choreographer.java': """
package android.view;
public class Choreographer {
    public interface FrameCallback { void doFrame(long timestamp); }
    private static final Choreographer clock = new Choreographer();
    public static Choreographer getInstance() { return clock; }
    private FrameCallback callback;
    public void postFrameCallback(FrameCallback f) {
        if (callback != null) throw new AssertionError("duplicate callback");
        callback = f;
    }
    public void removeFrameCallback(FrameCallback f) {
        if (callback == f) callback = null;
    }
    public void tick(long timestamp) {
        FrameCallback f = callback;
        callback = null;
        if (f != null) f.doFrame(timestamp);
    }
}
""",
    'android/opengl/GLSurfaceView.java': """
package android.opengl;
public class GLSurfaceView {
    public int frames;
    public void requestRender() { frames++; }
}
""",
    'ti/game/engine/SceneRenderer.java': """
package ti.game.engine;
public class SceneRenderer {
    public int fps;
    public int getMaxFps() { return fps; }
}
""",
    'ti/game/FrameTest.java': """
package ti.game;
import android.view.Choreographer;
import android.opengl.GLSurfaceView;
import ti.game.engine.SceneRenderer;

public class FrameTest {
    public static void main(String[] args) {
        Choreographer clock = Choreographer.getInstance();
        GLSurfaceView surface = new GLSurfaceView();
        SceneRenderer renderer = new SceneRenderer();
        FrameScheduler scheduler = new FrameScheduler(surface, renderer);
        for (int hz : new int[]{60, 90, 120}) {
            for (int cap : new int[]{0, 24, 30, 60, 90, 120}) {
                renderer.fps = cap;
                scheduler.setAttached(true);
                surface.frames = 0;
                int rate = cap == 0 ? hz : Math.min(hz, cap);
                for (int n = 0; n < hz * 10; n++) {
                    clock.tick(1_000_000_000L + n * 1_000_000_000L / hz);
                    int expected = n * rate / hz + 1;
                    assert surface.frames == expected : hz + "Hz at " + cap + " FPS, tick " + n;
                }
                scheduler.setAttached(false);
            }
        }
        surface.frames = 0;
        renderer.fps = 10;
        scheduler.setAttached(true);
        clock.tick(1_000_000_000L);
        clock.tick(1_016_666_667L);
        assert surface.frames == 1;
        renderer.fps = 60;
        clock.tick(1_033_333_333L);
        assert surface.frames == 2 : "new cap should take effect immediately";
        clock.tick(9_000_000_000L);
        clock.tick(9_008_333_333L);
        assert surface.frames == 3 : "no catch-up burst";
        scheduler.setPaused(true);
        scheduler.setAttached(false);
        scheduler.setAttached(true);
        clock.tick(10_000_000_000L);
        assert surface.frames == 3 : "paused view rendered";
        scheduler.setPaused(false);
        scheduler.setPaused(false);
        clock.tick(11_000_000_000L);
        scheduler.setAttached(false);
        clock.tick(12_000_000_000L);
        assert surface.frames == 4 : "resume or detach";
        System.out.println("Android frame caps, rate changes, stalls and lifecycle passed");
    }
}
""",
}

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as temp:
        for name, content in SOURCES.items():
            path = Path(temp, name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        source = ROOT / 'android/src/ti/game/FrameScheduler.java'
        subprocess.run(['javac', '-d', temp, source, *SOURCES], cwd=temp, check=True)
        subprocess.run(['java', '-ea', '-cp', temp, 'ti.game.FrameTest'], check=True)
