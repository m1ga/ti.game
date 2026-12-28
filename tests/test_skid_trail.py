#!/usr/bin/env python3
"""Check camera clipping and fading in the production skid-mark ring."""
from pathlib import Path
import subprocess
import tempfile

ENGINE = Path(__file__).resolve().parents[1] / 'android/src/ti/game/engine'
JAVA = """
package ti.game.engine;
class SpriteBatch {
    int count;
    float[] alphas = new float[1500];
    float[] starts = new float[1500];
    void drawLine(int texture, float x, float y, float x1, float y1,
                  float half, float r, float g, float b, float alpha) {
        starts[count] = x;
        alphas[count++] = alpha;
    }
    public static void main(String[] args) {
        SpriteBatch batch = new SpriteBatch();
        SkidTrail trail = new SkidTrail();
        trail.add(-10, 30, 80, 30, 2, 1);
        trail.add(-1, 0, -1, 60, 3, 1);
        trail.draw(batch, 1, 100, 0, 164, 64);
        assert batch.count == 0;
        trail.update(10);
        trail.add(0, 40, 64, 40, 2, 1);
        trail.draw(batch, 1, 0, 0, 64, 64);
        assert batch.count == 3 : "crossing, grazing and new strokes";
        assert Math.abs(batch.alphas[0] - .7f) < .0001f && batch.alphas[2] == 1;
        trail.update(24);
        batch.count = 0;
        trail.draw(batch, 1, 0, 0, 64, 64);
        assert batch.count == 1 && Math.abs(batch.alphas[0] - .28f) < .0001f;
        trail.update(10);
        assert trail.isEmpty();
        for (int i = 0; i < 1700; i++) trail.add(i, 0, i, 2, 1, 1);
        batch.count = 0;
        trail.draw(batch, 1, 0, 0, 1700, 64);
        assert batch.count == 1500 && batch.starts[0] == 200 && batch.starts[1499] == 1699;
        trail.clear();
        assert trail.isEmpty();
    }
}
"""

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, 'SpriteBatch.java').write_text(JAVA)
        subprocess.run(['javac', '-d', tmp, ENGINE / 'SkidTrail.java', 'SpriteBatch.java'], cwd=tmp, check=True)
        subprocess.run(['java', '-ea', '-cp', tmp, 'ti.game.engine.SpriteBatch'], check=True)
        print('Android skid trail passed')
