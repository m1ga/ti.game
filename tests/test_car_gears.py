#!/usr/bin/env python3
"""Run the real car update and gear properties with the same inputs on both platforms.

Run: python3 tests/test_car_gears.py (JDK, plus clang on macOS).
"""
from test_linear_damping import JAVA, OBJC, method, run

# Ordered samples: forward px/s, expected gear, expected rpm.
# Slowing from 100 to 80 holds second, but 79 drops back to first.
samples = [
    (0, 0, 900), (0.5, 0, 900), (50, 1, 4200), (100, 2, 4200),
    (99, 2, 4167), (80, 2, 3540), (79, 1, 6114), (99, 1, 7434),
    (400, 3, 7500), (500, 3, 7500), (50, 1, 4200), (-0.5, 0, 900),
    (-80, -1, 4200), (-200, -1, 7500), (150, 2, 5850),
]

java_proxy = 'android/src/ti/game/SpriteProxy.java'
objc_proxy = 'ios/Classes/TiGameSpriteProxy.m'
java = JAVA.split(' public static void main(')[0] + r"""
 static class Proxy {
  Sprite sprite = new Sprite();
  PROPERTIES
 }
 public static void main(String[] args) {
  for (int fps : new int[]{30, 60, 120}) {
   Proxy p = new Proxy();
   Sprite s = p.sprite;
   s.carMode = true;
   s.drag = 0;
   s.update(1f/fps);
   check(p.getGear() == 0 && p.getEngineRpm() == 0, "disabled");
   Object[] input = {100, 200, 400};
   p.setGearSpeeds(input);
   input[0] = 1;
   p.getGearSpeeds()[1] = 2;
   for (Object bad : new Object[]{"bad", new Object[]{true}, new Object[]{0}, new Object[]{1, 1},
       new Object[]{2, 1}, new Object[]{Float.NaN}, new Object[]{Float.POSITIVE_INFINITY}}) {
    p.setGearSpeeds(bad);
   }
   s.velocityX = 150; // sideways drift must not affect the tachometer
   SAMPLES
   s.maxSpeed = 150;
   s.update(1f/fps);
   check(p.getEngineRpm() == 5850, "independent of speed cap");
   p.setGearSpeeds(new Object[]{300});
   s.update(1f/fps);
   check(p.getGear() == 1 && p.getEngineRpm() == 4200, "reconfigured");
   p.setGearSpeeds(new Object[]{});
   check(p.getGear() == 0 && p.getEngineRpm() == 0, "cleared");
   Sprite a = new Sprite(), b = new Sprite();
   a.carMode = b.carMode = true;
   b.gearSpeeds = new float[]{100, 200, 400};
   for (int i = 0; i < fps * 4; i++) {
    a.throttle = b.throttle = i < fps * 2 ? 1 : -1;
    a.steering = b.steering = 0.6f;
    a.update(1f/fps); b.update(1f/fps);
    check(a.x == b.x && a.y == b.y && a.rotation == b.rotation && a.drifting == b.drifting
        && a.velocityX == b.velocityX && a.velocityY == b.velocityY, "physics unchanged");
   }
  }
  System.out.println("Java: " + (checks-failures) + "/" + checks + " passed");
  if (failures > 0) System.exit(1);
 }
}
"""
java = java.replace('PROPERTIES', '\n'.join(method(java_proxy, sig) for sig in (
    'public void setGearSpeeds(', 'public Object[] getGearSpeeds(', 'public int getGear(',
    'public int getEngineRpm(')))
java = java.replace('SAMPLES', '\n'.join(
    f's.velocityY = {-speed}f; s.update(1f/fps); check(p.getGear() == {gear} && p.getEngineRpm() == {rpm}, "speed {speed}");'
    for speed, gear, rpm in samples))

objc = OBJC.split('int main(void)')[0] + r"""
@interface Proxy : NSObject
@property TGSprite *sprite;
@end
@implementation Proxy
PROPERTIES
@end
int main(void) { @autoreleasepool {
 for (int fps = 30; fps <= 120; fps *= 2) {
  Proxy *p = [Proxy new];
  TGSprite *s = p.sprite = sprite();
  s.carMode = YES;
  s.drag = 0;
  [s update:1.f/fps];
  check(!p.gear.intValue && !p.engineRpm.intValue, "disabled");
  NSMutableArray *input = [@[@100, @200, @400] mutableCopy];
  [p setGearSpeeds:input];
  input[0] = @1;
  for (id bad in @[@"bad", @[@YES], @[@0], @[@1,@1], @[@2,@1], @[@(NAN)], @[@(INFINITY)]]) {
   [p setGearSpeeds:bad];
  }
  s.velocityX = 150;
  SAMPLES
  s.maxSpeed = 150;
  [s update:1.f/fps];
  check(p.engineRpm.intValue == 5850, "independent of speed cap");
  [p setGearSpeeds:@[@300]];
  [s update:1.f/fps];
  check(p.gear.intValue == 1 && p.engineRpm.intValue == 4200, "reconfigured");
  [p setGearSpeeds:@[]];
  check(!p.gear.intValue && !p.engineRpm.intValue, "cleared");
  TGSprite *a = sprite(), *b = sprite();
  a.carMode = b.carMode = YES;
  b.gearSpeeds = @[@100, @200, @400];
  for (int i = 0; i < fps * 4; i++) {
   a.throttle = b.throttle = i < fps * 2 ? 1 : -1;
   a.steering = b.steering = 0.6f;
   [a update:1.f/fps]; [b update:1.f/fps];
   check(a.x == b.x && a.y == b.y && a.rotation == b.rotation && a.drifting == b.drifting
       && a.velocityX == b.velocityX && a.velocityY == b.velocityY, "physics unchanged");
  }
 }
 printf("Obj-C: %d/%d passed\n", checks-failures, checks);
 return failures ? 1 : 0;
}}
"""
objc = objc.replace('PROPERTIES', '\n'.join(method(objc_proxy, sig) for sig in (
    '- (void)setGearSpeeds:', '- (NSArray *)gearSpeeds', '- (NSNumber *)gear', '- (NSNumber *)engineRpm')))
objc = objc.replace('SAMPLES', '\n'.join(
    f's.velocityY = {-speed}; [s update:1.f/fps]; check(p.gear.intValue == {gear} && p.engineRpm.intValue == {rpm}, "speed {speed}");'
    for speed, gear, rpm in samples))

if __name__ == '__main__':
    raise SystemExit(run(java, objc))
