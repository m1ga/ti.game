#!/usr/bin/env python3
"""Check collision candidate order and edge wrapping in the combined Android pass."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'android/src/ti/game/engine/Scene.java').read_text()
start = source.index('private void wrapAndCollectTagged(')
end = source.index('private void normalizeWrappedSprites(', start)
fixture = """
import java.util.*;
class WrapCheck {
    static class Sprite {
        String collisionGroup = "driver";
        boolean visible = true, wrapAround = true, wrapWorldX, screenFixed;
        float x = 107, y = -7, scaleX = 1, scaleY = 1;
        float drawHeight() { return 10; }
        float drawWidth() { return 10; }
    }
    static class Sprites extends AbstractList<Sprite> {
        final List<Sprite> items;
        int reads;
        Sprites(Sprite... sprites) { items = Arrays.asList(sprites); }
        public int size() { return items.size(); }
        public Sprite get(int i) { reads++; return items.get(i); }
    }
    float worldWidth, worldHeight;
    boolean worldWrapXEnabled;
    float normalizeWorldX(float x) { return x % worldWidth; }
    List<Sprite> tagged = new ArrayList<>();
    PRODUCTION

    public static void main(String[] args) {
        WrapCheck scene = new WrapCheck();
        Sprite first = new Sprite(), hidden = new Sprite(), decor = new Sprite(), last = new Sprite();
        hidden.visible = false;
        decor.collisionGroup = null;
        last.wrapAround = false;
        Sprites all = new Sprites(first, hidden, decor, last);
        all.reads = 0;
        scene.wrapAndCollectTagged(all);
        assert all.reads == all.size();
        assert scene.tagged.equals(Arrays.asList(first, last));
        assert first.x == 107 && first.y == -7;
        scene.worldWidth = scene.worldHeight = 100;
        scene.worldWrapXEnabled = first.wrapWorldX = decor.wrapWorldX = true;
        decor.screenFixed = true;
        hidden.visible = true;
        all.reads = 0;
        scene.wrapAndCollectTagged(all);
        assert all.reads == all.size();
        assert scene.tagged.equals(Arrays.asList(first, hidden, last));
        assert first.x == 7 && first.y == 105;
        assert hidden.x == -5 && decor.x == -5 && decor.y == 105;
        assert last.x == 107 && last.y == -7;
        scene.wrapAndCollectTagged(Collections.emptyList());
        assert scene.tagged.isEmpty();
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp, 'WrapCheck.java')
    path.write_text(fixture.replace('PRODUCTION', source[start:end]))
    subprocess.run(['javac', str(path)], check=True)
    subprocess.run(['java', '-ea', '-cp', tmp, 'WrapCheck'], check=True)
print('Android edge wrapping and collision candidates passed')
