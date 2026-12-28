#!/usr/bin/env python3
"""Exercise the Android pause and surface lifecycle with a real GL event queue."""

from pathlib import Path
import subprocess
import tempfile

from test_rope_pause import method

ROOT = Path(__file__).resolve().parents[1]
VIEW = 'android/src/ti/game/TiGameView.java'
SOURCES = {
    'android/content/Context.java': 'package android.content; public class Context {}',
    'android/view/SurfaceHolder.java': 'package android.view; public interface SurfaceHolder {}',
    'android/os/ConditionVariable.java': """
package android.os;
import java.util.concurrent.*;
public class ConditionVariable {
    public static final BlockingQueue<ConditionVariable> waits = new LinkedBlockingQueue<>();
    private final CountDownLatch latch = new CountDownLatch(1);
    public void open() { latch.countDown(); }
    public void block() {
        if (latch.getCount() == 0) return;
        waits.add(this);
        try { latch.await(); } catch (InterruptedException ex) { throw new AssertionError(ex); }
    }
    public static void expectIdle() throws Exception {
        ConditionVariable wait = waits.poll(2, TimeUnit.SECONDS);
        assert wait != null && wait.latch.getCount() == 1 : "GL thread did not go idle";
    }
}
""",
    'android/opengl/GLSurfaceView.java': """
package android.opengl;
import android.view.SurfaceHolder;
import java.util.concurrent.*;
public class GLSurfaceView {
    private final ExecutorService gl = Executors.newSingleThreadExecutor(r -> {
        Thread thread = new Thread(r);
        thread.setDaemon(true);
        return thread;
    });
    public boolean stopped;
    public GLSurfaceView(android.content.Context context) {}
    public void queueEvent(Runnable event) { gl.execute(event); }
    // Like the platform, wait for the GL thread to acknowledge surface changes.
    public void sync() {
        try { gl.submit(() -> {}).get(2, TimeUnit.SECONDS); }
        catch (Exception ex) { throw new AssertionError("GL thread blocked", ex); }
    }
    public void onPause() { sync(); stopped = true; }
    public void onResume() { sync(); stopped = false; }
    protected void onAttachedToWindow() { stopped = false; }
    protected void onDetachedFromWindow() { surfaceDestroyed(null); sync(); }
    public void surfaceCreated(SurfaceHolder holder) { sync(); }
    public void surfaceDestroyed(SurfaceHolder holder) { sync(); }
    public void surfaceChanged(SurfaceHolder holder, int format, int w, int h) { sync(); }
    public void surfaceRedrawNeededAsync(SurfaceHolder holder, Runnable done) {
        assert !stopped;
        queueEvent(done);
    }
}
""",
    'ti/game/PauseCheck.java': """
package ti.game;
import static android.os.ConditionVariable.expectIdle;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
public class PauseCheck {
    static class Activity {}
    static class SoundEngine {
        static void notifyActivityPaused() {}
        static void notifyActivityResumed() {}
    }
    static class Input { void releaseAll() {} }
    final Input input = new Input(), gamepadController = new Input();
    final GameSurfaceView glView = new GameSurfaceView(null);
    final PauseCheck frames = this, renderer = this;
    boolean renderingShutdown, renderingPaused, activityPaused, manualPaused, halted;
    void updateWindowRate() {}
    void updateDisplayRefreshRate() {}
    void resetClock() {}
    void setPaused(boolean value) { halted = value; }

    METHODS

    public static void main(String[] args) throws Exception {
        PauseCheck v = new PauseCheck();
        GameSurfaceView s = v.glView;
        v.pauseRendering();
        s.sync(); // No sleeping event before attachment.
        s.onAttachedToWindow();
        expectIdle();
        v.pauseRendering();
        v.onPause(null);
        v.onResume(null);
        assert v.halted && s.stopped : "activity resumed a manually paused game";

        AtomicInteger redraws = new AtomicInteger();
        s.surfaceRedrawNeededAsync(null, redraws::incrementAndGet);
        assert redraws.get() == 1 : "paused surface did not acknowledge redraw";
        s.surfaceChanged(null, 0, 64, 32);
        expectIdle();
        s.surfaceDestroyed(null);
        expectIdle();
        s.surfaceCreated(null);
        expectIdle();

        CountDownLatch work = new CountDownLatch(1);
        s.queueEvent(() -> s.queueEvent(work::countDown));
        assert work.await(2, TimeUnit.SECONDS) : "queued work starved";
        expectIdle();
        s.onDetachedFromWindow();
        s.sync();
        s.onAttachedToWindow();
        expectIdle();
        assert s.stopped : "reattachment resumed a paused game";

        v.onPause(null);
        v.resumeRendering();
        assert v.halted && s.stopped : "explicit resume bypassed background pause";
        v.onResume(null);
        assert !v.halted && !s.stopped;
        s.surfaceRedrawNeededAsync(null, redraws::incrementAndGet);
        s.sync();
        assert redraws.get() == 2 : "active redraw lost or repeated";
        for (int i = 0; i < 50; i++) {
            v.pauseRendering();
            v.resumeRendering();
        }
        s.sync();
        s.onDetachedFromWindow();
        System.out.println("Android manual pause, activity, GL work and surface lifecycle passed");
    }
}
""",
}

if __name__ == '__main__':
    methods = '\n'.join(method(VIEW, signature) for signature in (
        'private synchronized void updateRendering()', 'public void pauseRendering()',
        'public void resumeRendering()', 'public void onPause(Activity activity)',
        'public void onResume(Activity activity)',
    ))
    with tempfile.TemporaryDirectory() as temp:
        for name, source in SOURCES.items():
            path = Path(temp, name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(source.replace('METHODS', methods))
        surface = ROOT / 'android/src/ti/game/GameSurfaceView.java'
        subprocess.run(['javac', '-d', temp, surface, *SOURCES], cwd=temp, check=True)
        subprocess.run(['java', '-ea', '-cp', temp, 'ti.game.PauseCheck'], check=True, timeout=15)
