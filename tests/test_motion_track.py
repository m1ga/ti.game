#!/usr/bin/env python3
"""Exercise production motion buffers with scalar poses, without either renderer."""
from pathlib import Path
import platform
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / 'android/src/ti/game/engine'

JAVA = r'''
package ti.game.engine;
import java.nio.file.*;
import java.util.*;
class Sprite { float x,y,rotation,velocityX,velocityY,steering,throttle; boolean carMode; Object collisionGroup,attachTarget,scene; int zIndex; boolean visible; }
public class TrackCheck {
 Object lock = new Object();
 CAPTURE_BODY
 CAPTURE_METHODS
 public static void main(String[] args) throws Exception {
  Sprite s = new Sprite(), g = new Sprite();
  s.x=-2; s.rotation=355; s.zIndex=12;
  MotionTrack m = new MotionTrack(s,10);
  s.x=2; s.rotation=5; s.zIndex=32; m.step(.0625f);
  s.x=6; m.step(.0625f);
  double cut=m.crossing(0,0,1,0,5,0);
  assert cut==31.25 && m.crossing(0,0,-1,0,5,0)<0;
  assert m.crossing(0,6,1,0,5,0)<0 && m.crossing(0,0,1,0,5,40)<0;
  assert m.crossing(0,0,1,0,5,cut)<0 : "crossing repeated without a split";
  m.split(cut,false);
  s.x=10; m.step(.0625f);
  byte[] data=MotionTrack.encode(m.split(187.5,true));
  double[] p=MotionTrack.decode(data,156);
  assert p.length==20 && p[0]==0 && p[1]==0 && p[3]%360==0 && p[4]==12;
  assert p[5]==31.25 && p[6]==2 && p[9]==32 && p[15]==156.25;
  assert MotionTrack.decode(data,200)==null;
  Files.write(Path.of("java.bin"),data);
  data[16]^=1;
  assert MotionTrack.decode(data,156)==null;
  m.play(g,-1,p);
  m.step(.015625f);
  assert g.visible && g.x==1 && g.zIndex==11 && g.rotation%360==2.5f;
  m.step(.015625f);
  assert g.x==2 && g.zIndex==31;
  m.step(.0625f); m.step(.0625f);
  assert g.x==10 && g.visible;
  m.step(.015625f); assert !g.visible;
  // The next segment starts on the line. Polling from the cut must not find it again.
  for(int k=0;k<36;k++) {
   double dx=Math.cos(k*.17), dy=Math.sin(k*.17);
   s.x=(float)(700.3-3*dx); s.y=(float)(411.7-3*dy);
   MotionTrack lap=new MotionTrack(s,10);
   s.x=(float)(700.3+4*dx); s.y=(float)(411.7+4*dy); lap.step(.0625f);
   double t=lap.crossing(700.3,411.7,dx,dy,5,0);
   assert t>0;
   lap.split(t,false);
   assert lap.crossing(700.3,411.7,dx,dy,5,t)<0 : "crossing repeated after a split, direction "+k;
  }
  s.y=0;
  MotionTrack small=new MotionTrack(s,3);
  for(int i=0;i<10;i++) small.step(.0625f);
  assert small.split(625,true)==null;
  small.step(.0625f);
  assert small.split(687.5,true)!=null;
  TrackCheck scene=new TrackCheck();
  s.scene=g.scene=scene;
  assert scene.startMotionCapture(s,2);
  assert !scene.beginMotionTrack(s,10);
  scene.motion.step(0); scene.motion.step(.01);
  assert !scene.playMotionCapture(g,-1);
  scene.endMotionCapture(false);
  assert scene.startMotionCapture(s,10);
  s.rotation=355; scene.motion.step(0);
  s.rotation=5; scene.motion.step(.125);
  assert scene.playMotionCapture(g,-1);
  scene.motion.step(.25); scene.motion.step(.3125);
  assert g.visible && g.rotation%360==0;
  assert scene.endMotionCapture(true).contains("2,62.5,") && !g.visible;
  // Another scene owns the copy before the original scene gets a new frame.
  assert scene.startMotionCapture(s,10);
  scene.motion.step(0);
  assert scene.playMotionCapture(g,0);
  scene.motion.step(.1);
  g.scene = new TrackCheck();
  scene.endMotionCapture(false);
  assert g.visible : "ending a comparison hid a transferred copy";
  g.scene = scene;
  assert scene.beginMotionTrack(s,10);
  assert scene.playMotionTrack(g,0,MotionTrack.encode(p),156);
  scene.track.step(.015625f);
  g.scene = new TrackCheck();
  scene.endMotionTrack();
  assert g.visible : "ending a track hid a transferred copy";
 }
}
'''

APPLE = r'''
#import <Foundation/Foundation.h>
#import <assert.h>
@interface TGSprite : NSObject
@property float x, y, rotation, velocityX, velocityY, steering, throttle;
@property int zIndex;
@property BOOL visible,carMode;
@property (weak) id scene,collisionGroup,attachTarget;
@end
@implementation TGSprite
@end
TRACK_BODY
@interface Scene : NSObject
@property TGMotionTrack *motionTrack;
@property TGMotionCapture *motion;
@end
@implementation Scene { NSObject *_sprites; }
- (instancetype)init { if ((self=[super init])) _sprites=[NSObject new]; return self; }
TRACK_METHODS
@end
int main() { @autoreleasepool {
 Scene *scene=[Scene new];
 TGSprite *s=[TGSprite new], *g=[TGSprite new];
 s.scene=scene; g.scene=scene;
 s.x=-2; s.rotation=355; s.zIndex=12;
 assert([scene beginMotionTrack:s capacity:10]);
 TGMotionTrack *track=scene.motionTrack;
 s.x=2; s.rotation=5; s.zIndex=32; [track step:.0625f];
 s.x=6; [track step:.0625f];
 double cut=[scene motionCrossing:0 y:0 dx:1 dy:0 radius:5 since:0];
 assert(cut==31.25 && [scene motionCrossing:0 y:0 dx:-1 dy:0 radius:5 since:0]<0);
 assert([scene motionCrossing:0 y:6 dx:1 dy:0 radius:5 since:0]<0);
 assert([scene motionCrossing:0 y:0 dx:1 dy:0 radius:5 since:cut]<0);
 [scene splitMotionTrack:cut keep:NO];
 s.x=10; [track step:.0625f];
 NSString *archive=[scene splitMotionTrack:187.5 keep:YES];
 NSData *java=[NSData dataWithContentsOfFile:@"java.bin"];
 assert([archive isEqualToString:[java base64EncodedStringWithOptions:0]]);
 assert(![scene playMotionTrack:g offset:-1 encoded:archive duration:200]);
 assert([scene playMotionTrack:g offset:-1 encoded:archive duration:156]);
 [track step:.015625f];
 assert(g.visible && g.x==1 && g.zIndex==11 && fmod(g.rotation,360)==2.5);
 [track step:.015625f]; assert(g.x==2 && g.zIndex==31);
 [track step:.0625f]; [track step:.0625f]; assert(g.visible && g.x==10);
 [track step:.015625f]; assert(!g.visible);
 [scene endMotionTrack];
 assert(!scene.motionTrack);
 // The next segment starts on the line. Polling from the cut must not find it again.
 for (int k=0; k<36; k++) {
  double dx=cos(k*.17), dy=sin(k*.17);
  s.x=700.3-3*dx; s.y=411.7-3*dy;
  assert([scene beginMotionTrack:s capacity:10]);
  s.x=700.3+4*dx; s.y=411.7+4*dy; [scene.motionTrack step:.0625f];
  double t=[scene motionCrossing:700.3 y:411.7 dx:dx dy:dy radius:5 since:0];
  assert(t>0);
  [scene splitMotionTrack:t keep:NO];
  assert([scene motionCrossing:700.3 y:411.7 dx:dx dy:dy radius:5 since:t]<0);
  [scene endMotionTrack];
 }
 s.y=0;
 assert([scene startMotionCapture:s capacity:2]);
 assert(![scene beginMotionTrack:s capacity:10]);
 [scene.motion step:0]; [scene.motion step:.01];
 assert(![scene playMotionCapture:g zOffset:-1]);
 [scene endMotionCapture:NO];
 assert([scene startMotionCapture:s capacity:10]);
 s.rotation=355; [scene.motion step:0];
 s.rotation=5; [scene.motion step:.125];
 assert([scene playMotionCapture:g zOffset:-1]);
 [scene.motion step:.25]; [scene.motion step:.3125];
 assert(g.visible && fmod(g.rotation,360)==0);
 assert([[scene endMotionCapture:YES] containsString:@"2,62.500000,"] && !g.visible);
 Scene *other = [Scene new];
 assert([scene startMotionCapture:s capacity:10]);
 [scene.motion step:0];
 assert([scene playMotionCapture:g zOffset:0]);
 [scene.motion step:.1];
 g.scene=other;
 [scene endMotionCapture:NO];
 assert(g.visible);
 g.scene=scene;
 assert([scene beginMotionTrack:s capacity:10]);
 assert([scene playMotionTrack:g offset:0 encoded:archive duration:156]);
 [scene.motionTrack step:.015625f];
 g.scene=other;
 [scene endMotionTrack];
 assert(g.visible);
} return 0; }
'''

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        def run(*args):
            subprocess.run(args, cwd=tmp, check=True)
        scene = (ENGINE / 'Scene.java').read_text()
        capture = scene[scene.index('private volatile MotionCapture motion;'):scene.index('public boolean beginMotionTrack(')]
        methods = scene[scene.index('public boolean beginMotionTrack('):scene.index('/** Renders debug overlays')]
        Path(tmp, 'TrackCheck.java').write_text(JAVA.replace('CAPTURE_BODY', capture).replace('CAPTURE_METHODS', methods))
        run('javac', '-d', tmp, ENGINE / 'MotionTrack.java', 'TrackCheck.java')
        run('java', '-ea', '-cp', tmp, 'ti.game.engine.TrackCheck')
        print('Java motion track passed')
        if platform.system() == 'Darwin':
            scene = (ROOT / 'ios/Classes/TGScene.m').read_text()
            body = scene[scene.index('static const int TGTrackLimit'):scene.index('@interface TGScene ()')]
            methods = scene[scene.index('- (BOOL)beginMotionTrack:'):scene.index('- (void)clear\n')]
            Path(tmp, 'TrackCheck.m').write_text(APPLE.replace('TRACK_BODY', body).replace('TRACK_METHODS', methods))
            run('clang', '-fobjc-arc', '-framework', 'Foundation', 'TrackCheck.m', '-o', 'apple')
            run('./apple')
            print('Apple motion track and cross-platform archive passed')
