#!/usr/bin/env python3
"""Exercise the Android and Apple window counters on a deterministic display clock."""
from pathlib import Path
import platform
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
JAVA = """
import ti.game.engine.FrameStats;
class FrameStatsCheck {
    public static void main(String[] args) {
        FrameStats stats = new FrameStats();
        long step = 16_654_200;
        double hz = 1e9 / step;
        for (int i = 0; i <= 120; i++) {
            if (i == 88) continue;
            long end = i * step + (i % 3 == 0 ? 5_000_000 : 2_000_000);
            stats.addFrame(3, end, i == 0 ? 0 : (i == 89 ? 2 : 1) * step, step);
            if (i == 60 || i == 120) {
                FrameStats.Snapshot s = stats.closeWindow(end + 2_000_000);
                double expected = (i == 60 ? hz : hz * 59 / 60);
                assert Math.abs(s.fps - expected) < .0001 : s.fps;
                assert s.droppedFrames == (i == 60 ? 0 : 1);
                assert s.averageCpuMs == 3 && s.p95CpuMs == 3;
            }
        }
        stats.reset();
        stats.addFrame(2, 0, 0, step);
        assert stats.closeWindow(1_000_000_000).fps == 0;
    }
}
"""
APPLE = """
#import "TGFrameStats.h"
#include <assert.h>
int main(void) {
    @autoreleasepool {
        TGFrameStats *stats = [TGFrameStats new];
        double step = .0166542, hz = 1 / step;
        for (int i = 0; i <= 120; i++) {
            if (i == 88) continue;
            double end = i * step + (i % 3 == 0 ? .005 : .002);
            [stats addFrameCpuMs:3 presentMs:1 presented:i != 99 now:end
                       interval:(i == 89 ? 2 : 1) * step target:step];
            if (i == 60 || i == 120) {
                TGFrameStatsSnapshot s = [stats closeWindow:end + .002];
                double expected = i == 60 ? hz : hz * 58 / 60;
                assert(fabs(s.fps - expected) < .0001);
                assert(s.droppedFrames == (i == 60 ? 0 : 1));
                assert(s.presentFailures == (i == 60 ? 0 : 1));
                assert(s.averageCpuMs == 3 && s.p95CpuMs == 3);
            }
        }
        [stats reset];
        [stats addFrameCpuMs:2 presentMs:1 presented:YES now:0 interval:step target:step];
        assert([stats closeWindow:1].fps == 0);
    }
}
"""

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        def run(*args):
            subprocess.run(args, cwd=tmp, check=True)
        Path(tmp, 'FrameStatsCheck.java').write_text(JAVA)
        run('javac', '-d', tmp, ROOT / 'android/src/ti/game/engine/FrameStats.java', 'FrameStatsCheck.java')
        run('java', '-ea', '-cp', tmp, 'FrameStatsCheck')
        print('Android frame statistics passed')
        if platform.system() == 'Darwin':
            ios = ROOT / 'ios/Classes'
            Path(tmp, 'FrameStatsCheck.m').write_text(APPLE)
            run('clang', '-fobjc-arc', '-I', ios, '-framework', 'Foundation', '-framework', 'QuartzCore',
                ios / 'TGFrameStats.m', 'FrameStatsCheck.m', '-o', 'apple')
            run('./apple')
            print('Apple frame statistics passed')
