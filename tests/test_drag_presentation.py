#!/usr/bin/env python3
"""Run the renderer's drag selection and EGL transitions against a recording surface."""
from pathlib import Path
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parents[1] / 'android/src/ti/game/engine/SceneRenderer.java'


def block(source, signature):
    start = source.index(signature)
    brace = source.index('{', start)
    depth = 1
    for end in range(brace + 1, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if not depth:
            return source[start:end + 1]
    raise ValueError(signature)


JAVA = """
class DragCheck {
    static class Sprite {
        boolean visible = true, dragged;
    }
    static class Batch { void draw(Sprite s) {} }
    static class EGLExt {
        static int calls;
        static long last;
        static boolean accept = true;
        static boolean eglPresentationTimeANDROID(Object display, Object surface, long time) {
            assert surface != null;
            calls++;
            last = time;
            return accept;
        }
    }
    FIELDS
    Object display = new Object(), surface = new Object();
    Batch batch = new Batch();
    boolean inView(Sprite s, int l, int t, int r, int b) { return s.visible; }
    void frame(long now, Sprite... sprites) {
        int visibleSprites = 0, left = 0, top = 0, right = 64, bottom = 64;
        boolean dragging = false;
        for (Sprite s : sprites) {
            SELECT
        }
        PRESENT
    }
    public static void main(String[] args) {
        DragCheck a = new DragCheck(), b = new DragCheck();
        Sprite one = new Sprite(), two = new Sprite();
        a.frame(1, one, two);
        assert EGLExt.calls == 0;
        one.dragged = true;
        a.frame(2, one, two);
        assert EGLExt.calls == 1 && EGLExt.last == 2;
        b.frame(3, two); // A different view must leave its own surface alone.
        assert EGLExt.calls == 1;
        two.dragged = true;
        a.frame(4, one, two);
        one.dragged = false;
        a.frame(5, one, two);
        assert EGLExt.calls == 3 && EGLExt.last == 5;
        two.visible = false;
        EGLExt.accept = false;
        a.frame(6, one, two);
        assert EGLExt.calls == 4 && EGLExt.last == Long.MIN_VALUE;
        EGLExt.accept = true;
        a.frame(7, one); // Retry the failed reset after removal.
        a.frame(8);
        assert EGLExt.calls == 5 && EGLExt.last == Long.MIN_VALUE;
        one.dragged = true;
        b.surface = null;
        b.frame(9, one);
        assert EGLExt.calls == 5;
    }
}
"""


def main():
    code = SOURCE.read_text()
    draw = block(code, 'public void onDrawFrame')
    fields = code[code.index('private static final long AUTO_TIMESTAMP'):code.index('private EGLDisplay display;')]
    visible = block(draw[draw.index('boolean dragging = false;'):], 'if (inView(s, left, top, right, bottom))')
    present = block(draw, 'if (surface != null &&')
    fixture = JAVA.replace('FIELDS', fields).replace('SELECT', visible).replace('PRESENT', present)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'DragCheck.java'
        path.write_text(fixture)
        subprocess.run(['javac', str(path)], check=True)
        subprocess.run(['java', '-ea', '-cp', folder, 'DragCheck'], check=True)
    print('Android drag presentation checks passed')


if __name__ == '__main__':
    main()
