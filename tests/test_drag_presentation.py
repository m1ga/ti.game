#!/usr/bin/env python3
"""Run projection, mask order and drag selection against a recording surface."""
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
import java.util.*;
class DragCheck {
    static class Sprite {
        boolean visible = true, dragged, screenFixed;
        float x = 12, y = 16, scaleX = -2, scaleY = 1, anchorX = .5f, anchorY = .5f, glowBlur;
        float opacity = .75f;
        Object sheet;
        int blendMode;
        int widths, heights, opacities;
        float drawWidth() { widths++; return 10; }
        float drawHeight() { heights++; return 8; }
        float effectiveOpacity() { opacities++; return opacity; }
    }
    static class SpriteBatch {
        static final int BLEND_LIGHT = 4, BLEND_LIT_COVER = 6, BLEND_LIGHT_ACCENT = 7;
        List<Sprite> seen = new ArrayList<>();
        int draws, xs, ys;
        float parallaxX(Sprite s) { xs++; return s.x; }
        float parallaxY(Sprite s) { ys++; return s.y; }
        void draw(Sprite s, float x, float y, float w, float h, float opacity) {
            assert x == s.x && y == s.y && w == 10 && h == 8 && opacity == s.opacity;
            seen.add(s);
            draws++;
        }
    }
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
    SpriteBatch batch = new SpriteBatch();
    int surfaceWidth = 64, surfaceHeight = 64;
    void ensureSheetLoaded(Object sheet) {}
    CULL
    void frame(long now, Sprite... input) {
        List<Sprite> sprites = Arrays.asList(input);
        int visibleSprites = 0, left = 0, top = 0, right = 64, bottom = 64;
        batch.seen.clear();
        PREPARE
        if (hasLight) { MASK }
        boolean dragging = false;
        int slot = 0;
        for (int i = 0; i < sprites.size(); i++) {
            Sprite s = sprites.get(i);
            SELECT
        }
        PRESENT
    }
    public static void main(String[] args) {
        DragCheck a = new DragCheck(), b = new DragCheck();
        Sprite one = new Sprite(), two = new Sprite();
        a.frame(1, one, two);
        assert EGLExt.calls == 0;
        assert a.batch.draws == 2 && a.batch.xs == 2 && a.batch.ys == 2;
        assert one.widths == 1 && one.heights == 1 && one.opacities == 1;
        assert !a.project(one, 100, 100, 164, 164, a.scratch);
        one.screenFixed = true;
        assert a.project(one, 100, 100, 164, 164, a.scratch);
        one.screenFixed = false;
        one.opacity = 0;
        assert !a.project(one, 0, 0, 64, 64, a.scratch);
        one.opacity = .75f;
        Sprite light = new Sprite(), cover = new Sprite(), accent = new Sprite();
        light.blendMode = SpriteBatch.BLEND_LIGHT;
        cover.blendMode = SpriteBatch.BLEND_LIT_COVER;
        accent.blendMode = SpriteBatch.BLEND_LIGHT_ACCENT;
        a.frame(1, light, one, cover, accent);
        assert a.batch.seen.equals(Arrays.asList(light, cover, accent, light, one, cover, accent));
        for (Sprite s : Arrays.asList(light, cover, accent)) {
            assert s.widths == 1 && s.heights == 1 && s.opacities == 1;
        }
        light.x = 180;
        light.dragged = true;
        accent.visible = false;
        a.frame(1, light, one, cover, accent);
        assert a.batch.seen.equals(Arrays.asList(one, cover)) && EGLExt.calls == 0;
        light.x = 12;
        light.opacity = 0;
        a.frame(1, light, cover);
        assert a.batch.seen.equals(Arrays.asList(cover));
        light.opacity = .75f;
        light.dragged = false;
        a.frame(1, cover, light);
        assert a.batch.seen.equals(Arrays.asList(cover, light, cover, light));
        a.frame(1, one);
        assert a.batch.seen.equals(Arrays.asList(one));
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
    cull = code[code.index('private static final class Projection'):code.index('@Override', code.index('private boolean project('))]
    prepare = draw[draw.index('boolean hasLight = false;'):draw.index('for (ParticleEmitter e : emitters)')]
    mask = block(draw, 'for (int i = 0; i < maskCount; i++)')
    start = draw.index('Projection item = scratch;')
    visible = draw[start:draw.index('if (item.opacity > 0f)', start)] + block(draw[start:], 'if (item.opacity > 0f)')
    present = block(draw, 'if (surface != null &&')
    fixture = JAVA.replace('CULL', cull).replace('FIELDS', fields).replace('SELECT', visible).replace('PRESENT', present)
    fixture = fixture.replace('PREPARE', prepare).replace('MASK', mask)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'DragCheck.java'
        path.write_text(fixture)
        subprocess.run(['javac', str(path)], check=True)
        subprocess.run(['java', '-ea', '-cp', folder, 'DragCheck'], check=True)
    print('Android projection, mask order and drag presentation checks passed')


if __name__ == '__main__':
    main()
