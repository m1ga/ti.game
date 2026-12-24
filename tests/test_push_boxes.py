"""Compile the real contact solver on both platforms with two candidate bodies.
The fixture replaces the grid, geometry accessors and event sink, not the SAT or impulses.
"""
from pathlib import Path
import platform
import subprocess
import tempfile
from test_linear_damping import method

cases = """
  a.obbHitbox = b.obbHitbox = YES;
  a.visible = b.visible = YES;
  a.mass = b.mass = 1;
  a.solidMode = b.solidMode = 2;
  b.taggedIndex = 1;
  a.restitution = 1;
  a.velocityY = 100;
  b.y = 48;
  STEP
  assert(CLOSE(b.y-a.y,52) && CLOSE(a.velocityY,0) && CLOSE(b.velocityY,100));
  assert(CLOSE(a.contactY,a.y+26) && CLOSE(b.contactY,a.contactY));
  // A box face is 26 px from its center, but the circle radius is only 15.5.
  b.obbHitbox = NO; b.circleHitbox = YES;
  a.y = 0; b.y = 40;
  a.velocityY = 100; b.velocityY = 0;
  STEP
  assert(CLOSE(a.contactY,b.y-15.5f) && CLOSE(b.contactY,a.y+26));
  a.obbHitbox = NO; a.circleHitbox = YES;
  b.obbHitbox = YES; b.circleHitbox = NO;
  a.y = 40; b.y = 0;
  a.velocityY = 0; b.velocityY = 100;
  STEP
  assert(CLOSE(a.contactY,a.y-15.5f) && CLOSE(b.contactY,b.y+26));
  a.obbHitbox = YES; a.circleHitbox = NO;
  a.velocityY = 0;
  a.x = a.y = b.y = 0;
  b.x = 30;
  a.velocityX = 30;
  b.velocityY = 10;
  STEP
  assert(CLOSE(b.x-a.x,31) && CLOSE(b.velocityX,30) && CLOSE(b.velocityY,10));
  a.angle = b.angle = 1.57079633f;
  a.x = 0; b.x = 49;
  a.velocityX = 100; b.velocityX = -100;
  STEP
  assert(CLOSE(b.x-a.x,52) && CLOSE(b.velocityX,100) && CLOSE(a.velocityX,-100));
  b.angle = 0;
  a.x = 0; b.x = 40;
  STEP
  assert(CLOSE(b.x-a.x,41.5f));
  b.x = 45;
  a.x = 0;
  STEP
  assert(CLOSE(b.x,45) && CLOSE(a.x,0));
  // Oblique contact with a 1:3 mass ratio. The lighter box moves
  // three times as far and the tangential velocity stays unchanged.
  a.mass = 1; b.mass = 3;
  a.angle = b.angle = .7853981634f;
  a.x = a.y = 0; b.x = b.y = 19.091883f;
  a.velocityX = 80; a.velocityY = 40; b.velocityX = b.velocityY = 0;
  STEP
  assert(CLOSE(a.x,-2.12132f) && CLOSE(b.x,19.79899f));
  assert(CLOSE(a.velocityX,-10) && CLOSE(a.velocityY,-50) && CLOSE(b.velocityX,30) && CLOSE(b.velocityY,30));
  // A plain rect still falls through to the one-sided solver.
  a.mass = b.mass = 1;
  a.x = a.y = b.y = 0; b.x = 20;
  b.obbHitbox = NO;
  STEP
  assert(CLOSE(b.x-a.x,20));

  // A horizontal strike on a -45 degree face sends the ball up and right.
  a.angle = -.7853981634f;
  a.velocityX = 100; a.velocityY = b.velocityX = b.velocityY = 0;
  b.x = 21; b.y = -21; b.circleHitbox = YES;
  STEP
  assert(CLOSE(b.velocityX,50) && CLOSE(b.velocityY,-50));
  assert(CLOSE(a.velocityX,50) && CLOSE(a.velocityY,50));

  // Reverse insertion order. The normal must still point from b to a.
  a.obbHitbox = NO; a.circleHitbox = YES;
  b.obbHitbox = YES; b.circleHitbox = NO; b.angle = -.7853981634f;
  a.x = 21; a.y = -21; b.x = b.y = 0;
  b.velocityX = 100; a.velocityX = a.velocityY = b.velocityY = 0;
  STEP
  assert(CLOSE(a.velocityX,50) && CLOSE(a.velocityY,-50));
  assert(CLOSE(b.velocityX,50) && CLOSE(b.velocityY,50));
  a.mass = 3;
  a.x = 21; a.y = -21; b.x = b.y = 0;
  b.velocityX = 100; a.velocityX = a.velocityY = b.velocityY = 0;
  STEP
  assert(CLOSE(a.velocityX,25) && CLOSE(a.velocityY,-25));
  assert(CLOSE(b.velocityX,25) && CLOSE(b.velocityY,75));
  // A gap, a separating pair, and a non-push target must not launch the ball.
  a.x = 22; a.y = -22; b.x = b.y = 0;
  b.velocityX = 100; a.velocityX = a.velocityY = b.velocityY = 0;
  STEP
  assert(CLOSE(a.x,22) && CLOSE(a.velocityX,0));
  a.x = 21; a.y = -21; b.velocityX = -100;
  STEP
  assert(CLOSE(a.velocityX,0) && CLOSE(b.velocityX,-100));
  a.x = 21; a.y = -21; b.x = b.y = 0;
  b.velocityX = 100; b.solidMode = 0;
  STEP
  assert(CLOSE(a.x,21) && CLOSE(a.velocityX,0));
  a.mass = 1; b.solidMode = 2;
  b.velocityX = 0;
  a.obbHitbox = b.obbHitbox = NO;
  a.circleHitbox = b.circleHitbox = YES;
  a.x = a.y = 0; b.x = 29;
  STEP
  assert(CLOSE(b.x-a.x,31));
  b.solidMode = 0;
  b.x = 29; a.x = 0;
  STEP
  assert(CLOSE(b.x-a.x,29));
"""

java = """
import java.util.*;
class Push {
 static class Sprite {
  static final int SOLID_PUSH=2;
  boolean solidImpactListening=true;
  float frameAccelX,frameAccelY,contactY;
  boolean shouldEmitSolidImpact(Sprite other,float speed,float time,Push scene){return speed>0;}
  void computeAABB(float[] p){throw new AssertionError();}
  int taggedIndex,solidMode;
  boolean visible,obbHitbox,circleHitbox;
  String collisionGroup="car";
  Set<String> solidWith=Collections.singleton("car");
  float x,y,velocityX,velocityY,mass,restitution,angle;
  void hitCenter(float[] p){p[0]=x;p[1]=y;}
  float hitRadius(){return 15.5f;}
  void hitBox(float[] p){hitCenter(p); p[2]=15.5f;p[3]=26;p[4]=angle;}
 }
 float[] centerA=new float[2],centerB=new float[2],boxA=new float[5],boxB=new float[5],
         contact=new float[3],satAxes=new float[8];
 float MIN_MASS=.001f,SLOP=.5f;
 List<Sprite> tagged;
 Push broadphase=this;
 List<Sprite> queryShape(Sprite a){return tagged;}
 float periodicOffsetX(Sprite a,Sprite b){return 0;}
 void shiftedHitCenter(Sprite b,float off,float[] p){b.hitCenter(p);}
 void shiftedHitBox(Sprite b,float off,float[] p){b.hitBox(p);}
 float physicsTime;
 float[] impactPoint=new float[2],impactBox=new float[5],impactAabb=new float[4];
 void fireSolidImpact(Sprite a,Sprite b,float x,float y,float speed,float e,boolean fire){
  if(fire) a.contactY=impactPoint[1];
 }
 static boolean CLOSE(float a,float b){return Math.abs(a-b)<.001;}
 METHODS
 public static void main(String[] args){
  Push scene=new Push();
  Sprite a=new Sprite(),b=new Sprite();
  scene.tagged=Arrays.asList(a,b);
  CASES
 }
}
"""

objc = """
#import <Foundation/Foundation.h>
#define TGMinMass .001f
#define TGSlop .5f
#define TGSolidPush 2
#define CLOSE(a,b) (fabsf((a)-(b))<.001f)
@interface TGSprite : NSObject
@property float frameAccelX,frameAccelY,contactY;
@property int taggedIndex,solidMode;
@property BOOL visible,obbHitbox,circleHitbox;
@property float x,y,velocityX,velocityY,mass,restitution,angle;
@end
@implementation TGSprite
- (BOOL)solidImpactListening{return YES;}
- (BOOL)shouldEmitSolidImpactWith:(TGSprite *)b speed:(float)s physicsTime:(float)t scene:(id)scene{return s>0;}
- (void)computeAABB:(float *)p{assert(0);}
- (NSSet *)solidWith{return [NSSet setWithObject:@"car"];}
- (NSString *)collisionGroup{return @"car";}
- (void)hitCenter:(float *)p{p[0]=_x;p[1]=_y;}
- (float)hitRadius{return 15.5f;}
- (void)hitBox:(float *)p{[self hitCenter:p];p[2]=15.5f;p[3]=26;p[4]=_angle;}
@end
@interface Push : NSObject {
 float _centerA[2],_centerB[2],_boxA[5],_boxB[5],_contact[3],_satAxes[8];
 float _physicsTime,_impactPoint[2],_impactBox[5],_impactAabb[4];
 __weak Push *_broadphase;
}
@property (strong) NSArray *tagged;
@end
@implementation Push
- (NSArray *)queryShape:(TGSprite *)a{return _tagged;}
- (float)periodicOffsetFrom:(TGSprite *)a to:(TGSprite *)b{return 0;}
- (void)shiftedHitCenter:(TGSprite *)b offsetX:(float)x out:(float *)p{[b hitCenter:p];}
- (void)shiftedHitBox:(TGSprite *)b offsetX:(float)x out:(float *)p{[b hitBox:p];}
- (void)fireSolidImpactFor:(TGSprite *)a other:(TGSprite *)b normalX:(float)x normalY:(float)y
 speed:(float)s restitution:(float)e enabled:(BOOL)fire {
 if(fire) a.contactY=_impactPoint[1];
}
METHODS
- (void)run {
 _broadphase=self;
 TGSprite *a=[TGSprite new], *b=[TGSprite new];
 _tagged=@[a,b];
 CASES
}
@end
int main(){@autoreleasepool{[[Push new] run];}return 0;}
"""

def run():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        methods = '\n'.join(method('android/src/ti/game/engine/Scene.java', sig) for sig in (
            'private boolean circleVsObb(', 'private boolean obbVsObb(', 'private boolean boxContact(', 'private boolean orientedContact(',
            'private void supportPoint(', 'private void dispatchBilateralSolidImpact(',
            'private boolean bilateralPair(', 'private void resolveBilateralPairs('))
        checks = cases.replace('STEP','scene.resolveBilateralPairs(scene.tagged);').replace('YES','true').replace('NO','false')
        (root/'Push.java').write_text(java.replace('METHODS',methods).replace('CASES',checks))
        subprocess.run(['javac','Push.java'],cwd=root,check=True)
        subprocess.run(['java','-ea','Push'],cwd=root,check=True)
        print('Java:', cases.count('STEP'), 'push cases passed')
        if platform.system() != 'Darwin':
            return
        methods = '\n'.join(method('ios/Classes/TGScene.m', sig) for sig in (
            '- (BOOL)circleAtX:', '- (BOOL)obb:', '- (BOOL)boxContact:', '- (BOOL)orientedContact:',
            '- (void)supportPointFor:', '- (void)dispatchBilateralSolidImpactFor:',
            '- (BOOL)isBilateralPair:', '- (void)resolveBilateralPairs:'))
        checks = cases.replace('STEP','[self resolveBilateralPairs:_tagged];')
        (root/'Push.m').write_text(objc.replace('METHODS',methods).replace('CASES',checks))
        subprocess.run(['clang','-fobjc-arc','-framework','Foundation','Push.m','-o','push'],cwd=root,check=True)
        subprocess.run(['./push'],cwd=root,check=True)
        print('Objective-C:', cases.count('STEP'), 'push cases passed')

if __name__ == '__main__':
    run()
