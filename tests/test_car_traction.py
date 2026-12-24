#!/usr/bin/env python3
"""Exercise production car physics and proxy setters with identical input on both platforms."""
from test_linear_damping import JAVA, OBJC, method, run

# Measure motion independently of the sprite angle. The velocity cross
# product gives the sideways change per step, including traction recovery.
cases = r"""
 for (int fps = 30; fps <= 120; fps *= 2) {
  for (int pedal = -1; pedal <= 1; pedal += 2) {
   double previous = 0;
   for (int side = -1; side <= 1; side++) {
    NEW_CAR
    s.velocityY = -150;
    s.throttle = pedal;
    s.wheelContacts = side < 0 ? LEFT_CONTACT : (side > 0 ? RIGHT_CONTACT : EVEN_CONTACT);
    for (int i = 0; i < fps / 6; i++) { STEP }
    if (side == 0) check(ABS(s.rotation) < .001, "uniform contacts");
    else if (side < 0) previous = s.rotation;
    else check(ABS(previous) > .01 && ABS(previous + s.rotation) < .001, "mirrored yaw");
   }
  }
  {
   NEW_CAR
   s.velocityY = -150;
   s.throttle = 1;
   s.wheelContacts = LEFT_CONTACT;
   STEP
   s.carMode = false;
   STEP
   s.carMode = true;
   s.wheelContacts = EVEN_CONTACT;
   s.rotation = 0;
   s.velocityX = 0;
   s.velocityY = -150;
   STEP
   check(ABS(s.rotation) < .001, "no residual yaw after leaving car mode");
  }
  for (int side = -1; side <= 1; side += 2) {
   for (int speed = 248; speed <= 360; speed += 112) {
    NEW_CAR
    s.maxSpeed = speed;
    s.velocityY = -speed;
    s.steering = side;
    s.throttle = 1;
    s.drag = .52f;
    s.enginePower = 328;
    s.grip = 5;
    s.skidThreshold = 22;
    double peak = 0;
    float x = 0, y = 0, heading = 0;
    for (int i = 0; i < 2 * fps; i++) {
     if (i == fps) { x = s.x; y = s.y; heading = s.rotation; }
     double vx = s.velocityX, vy = s.velocityY;
     STEP
     double lat = ABS(vx*s.velocityY - vy*s.velocityX)*fps/speed;
     if (lat > peak) peak = lat;
    }
    double turn = (s.rotation-heading)*PI/180;
    double radius = HYPOT(s.x-x, s.y-y)/(2*ABS(SIN(turn/2)));
    check(peak <= 410.1 && peak > 409, "cornering budget");
    check(ABS(radius - speed*speed/410.0) < .5, "measured radius");
    check(turn * side > 0 && s.drifting, "slip on both sides");
    check(ABS(HYPOT(s.velocityX,s.velocityY)-speed) < .001, "total speed");
    double vx = s.velocityX, vy = s.velocityY;
    heading = s.rotation;
    s.steering = -side;
    STEP
    check((s.rotation-heading)*side < 0, "countersteer heading");
    check((vx*s.velocityY-vy*s.velocityX)*side < 0, "countersteer trajectory");
    heading = s.rotation;
    s.steering = 0;
    STEP
    check(s.rotation == heading, "center stops yaw");
    // The slip can already be below the mark threshold after reversing.
    double sideways = ABS(s.velocityX*COS(heading*PI/180) + s.velocityY*SIN(heading*PI/180));
    check(sideways > 1, "lateral motion persists");
    for (int i = 0; i < fps; i++) { STEP }
    sideways = ABS(s.velocityX*COS(heading*PI/180) + s.velocityY*SIN(heading*PI/180));
    check(sideways < 1 && !s.drifting && s.rotation == heading, "grip recovers");
   }
   for (int speed = -94; speed <= 94; speed += 94) {
    NEW_CAR
    s.drag = 0;
    s.velocityY = -speed;
    s.steering = side;
    for (int i = 0; i < fps; i++) { STEP }
    check(ABS(s.rotation - side*speed*71.44/94) < .02, "parking and reverse");
    check(!s.drifting, "low demand keeps grip");
   }
   {
    NEW_CAR
    s.velocityY = -248;
    s.steering = .25f * side;
    s.drag = 0;
    for (int i = 0; i < fps; i++) { STEP }
    check(ABS(s.rotation - side*44.71) < .03 && !s.drifting, "small correction");
    s.wheelbase = 0;
    s.turnRate = 190;
    s.steering = side;
    float heading = s.rotation;
    STEP
    check(ABS(s.rotation-heading-side*190.0/fps) < .001, "turnRate ignores limit");
   }
  }
 }
"""

java = JAVA.split(' public static void main(')[0] + r"""
 static class Proxy {
  Sprite sprite = new Sprite();
  PROPERTIES
 }
 public static void main(String[] args) {
  Proxy p = new Proxy();
  p.setMaxLateralAcceleration(410);
  for(Object bad : new Object[]{null, "410", true, -1, Float.NaN, Float.POSITIVE_INFINITY}) {
   p.setMaxLateralAcceleration(bad);
   check(p.getMaxLateralAcceleration() == 410, "invalid setting");
  }
  p.setMaxLateralAcceleration(0);
  check(p.getMaxLateralAcceleration() == 0, "disabled");
  CASES
  System.out.println("Java: " + (checks-failures) + "/" + checks + " passed");
  if (failures > 0) System.exit(1);
 }
}
"""
objc = OBJC.split('int main(void)')[0] + r"""
@interface Proxy:NSObject
@property TGSprite *sprite;
@end
@implementation Proxy
PROPERTIES
@end
int main(void) { @autoreleasepool {
 Proxy *p = [Proxy new];
 p.sprite = sprite();
 [p setMaxLateralAcceleration:@410];
 for (id bad in @[[NSNull null], @"410", @YES, @(-1), @(NAN), @(INFINITY)]) {
  [p setMaxLateralAcceleration:bad];
  check([p maxLateralAcceleration].floatValue == 410, "invalid setting");
 }
 [p setMaxLateralAcceleration:@0];
 check([p maxLateralAcceleration].floatValue == 0, "disabled");
 CASES
 printf("Obj-C: %d/%d passed\n", checks-failures, checks);
 return failures ? 1 : 0;
}}
"""

def fixture(template, apple):
    if apple:
        proxy = 'ios/Classes/TiGameSpriteProxy.m'
        signatures = ['- (void)setMaxLateralAcceleration:', '- (NSNumber *)maxLateralAcceleration']
        create, step = 'TGSprite *s = sprite(); s.carMode = YES;', '[s update:1.f/fps];'
        names = ('fabs', 'hypot', 'sin', 'cos', 'M_PI')
    else:
        proxy = 'android/src/ti/game/SpriteProxy.java'
        signatures = ['public void setMaxLateralAcceleration(', 'public float getMaxLateralAcceleration(']
        create, step = 'Sprite s = new Sprite(); s.carMode = true;', 's.update(1.f/fps);'
        names = ('Math.abs', 'Math.hypot', 'Math.sin', 'Math.cos', 'Math.PI')
    create += ' s.wheelbase = 32; s.maxSteeringAngle = 23; s.maxLateralAcceleration = 410;'
    body = cases.replace('NEW_CAR', create).replace('STEP', step)
    for key, name in zip(('ABS', 'HYPOT', 'SIN', 'COS', 'PI'), names):
        body = body.replace(key, name)
    road = [1,1,1,0.52]
    dirt = [0.6,0.5,0.65,1.0]
    for key, values in [('LEFT', dirt+road), ('RIGHT', road+dirt), ('EVEN', road+road)]:
        parts = ','.join(('@' if apple else '') + str(x) + ('f' if not apple else '') for x in values*2)
        body = body.replace(key+'_CONTACT', '@['+parts+']' if apple else 'new float[]{'+parts+'}')
    methods = '\n'.join(method(proxy, sig) for sig in signatures)
    return template.replace('PROPERTIES', methods).replace('CASES', body)


if __name__ == '__main__':
    raise SystemExit(run(fixture(java, False), fixture(objc, True)))
