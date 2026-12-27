#!/usr/bin/env python3
"""Drive the production Android frame scheduler with deterministic display ticks."""

from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {
    'android/os/Process.java': """
package android.os;
public class Process {
    public static final int THREAD_PRIORITY_DISPLAY = -4;
}
""",
    'android/os/HandlerThread.java': """
package android.os;
import java.util.concurrent.*;
public class HandlerThread {
    public static HandlerThread current;
    private final ExecutorService loop = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r);
        t.setDaemon(true);
        return t;
    });
    public HandlerThread(String name, int priority) { current = this; }
    public void start() {}
    public HandlerThread getLooper() { return this; }
    public void post(Runnable r) { loop.execute(r); }
    public void sync(Runnable r) throws Exception { loop.submit(r).get(2, TimeUnit.SECONDS); }
    public void quitSafely() { loop.shutdown(); }
    public void checkStopped() throws Exception {
        assert loop.awaitTermination(2, TimeUnit.SECONDS) : "thread leaked";
    }
}
""",
    'android/os/Handler.java': """
package android.os;
public class Handler {
    private final HandlerThread thread;
    public Handler(HandlerThread thread) { this.thread = thread; }
    public void post(Runnable r) { thread.post(r); }
}
""",
    'android/view/Choreographer.java': """
package android.view;
public class Choreographer {
    public interface FrameCallback { void doFrame(long timestamp); }
    private static final ThreadLocal<Choreographer> clock = ThreadLocal.withInitial(Choreographer::new);
    public static Choreographer getInstance() { return clock.get(); }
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
    public long requested;
    public int getMaxFps() { return fps; }
    public void setFrameTimeNanos(long now) { requested = now; }
}
""",
    'ti/game/FrameTest.java': """
package ti.game;
import android.os.HandlerThread;
import android.view.Choreographer;
import android.opengl.GLSurfaceView;
import ti.game.engine.SceneRenderer;

public class FrameTest {
    static void tick(long time) throws Exception {
        // The caller waits here without processing main-thread callbacks.
        HandlerThread.current.sync(() -> Choreographer.getInstance().tick(time));
    }
    public static void main(String[] args) throws Exception {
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
                    tick(1_000_000_000L + n * 1_000_000_000L / hz);
                    int expected = n * rate / hz + 1;
                    assert surface.frames == expected : hz + "Hz at " + cap + " FPS, tick " + n;
                }
                scheduler.setAttached(false);
                HandlerThread.current.checkStopped();
            }
        }
        // Slightly fast phone panels must not accumulate an entire extra tick.
        // The requested time must stay on the display clock, even on capped frames.
        for (int cap : new int[]{60, 30}) {
            renderer.fps = cap;
            scheduler.setAttached(true);
            surface.frames = 0;
            long expectedTime = 0;
            for (int n = 0; n < 3600; n++) {
                long timestamp = 1_000_000_000L + n * 16_654_200L + (n % 3 - 1) * 12_000L;
                // A short excursion cannot throw the cap off phase for later ticks.
                if (n % 900 >= 100 && n % 900 < 120) timestamp -= 250_000L;
                tick(timestamp);
                if (n % (60 / cap) == 0) expectedTime = timestamp;
                assert surface.frames == n * cap / 60 + 1 : "cadence drift at " + n;
                assert renderer.requested == expectedTime : "wrong time at " + n;
            }
            scheduler.setAttached(false);
            HandlerThread.current.checkStopped();
        }
        surface.frames = 0;
        renderer.fps = 10;
        scheduler.setAttached(true);
        tick(1_000_000_000L);
        tick(1_016_666_667L);
        assert surface.frames == 1;
        renderer.fps = 60;
        tick(1_033_333_333L);
        assert surface.frames == 2 : "new cap should take effect immediately";
        tick(9_000_000_000L);
        tick(9_008_333_333L);
        assert surface.frames == 3 : "no catch-up burst";
        scheduler.setPaused(true);
        scheduler.setAttached(false);
        scheduler.setAttached(true);
        tick(10_000_000_000L);
        assert surface.frames == 3 : "paused view rendered";
        scheduler.setPaused(false);
        scheduler.setPaused(false);
        tick(11_000_000_000L);
        scheduler.setAttached(false);
        HandlerThread.current.checkStopped();
        scheduler.setAttached(true);
        tick(12_000_000_000L);
        assert surface.frames == 5 : "reattach";
        scheduler.close();
        HandlerThread.current.checkStopped();
        HandlerThread last = HandlerThread.current;
        scheduler.setAttached(true);
        assert HandlerThread.current == last : "closed scheduler restarted";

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
