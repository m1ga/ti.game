#!/usr/bin/env python3
"""Check the traveled arc of the production Sprite updates on Android and iOS.

Run: python3 tests/test_car_steering.py (JDK, plus clang on macOS).
"""
from test_linear_damping import JAVA, OBJC, run

# Start facing up. Recover the radius from the traveled chord and heading
# change, so rotating the artwork without steering the velocity fails too.
java = JAVA.split(' public static void main(')[0] + r"""
 public static void main(String[] args) {
  for (int fps : new int[]{30, 60, 120}) {
   for (float speed : new float[]{-94, 0, 35, 94, 248, 360}) {
    for (float input : new float[]{-1, -0.375f, 0, 0.375f, 1}) {
     Sprite s = new Sprite();
     s.carMode = true;
     s.drag = 0;
     s.wheelbase = 32;
     s.maxSteeringAngle = 23;
     s.steering = input;
     s.velocityY = -speed;
     for (int i = 0; i < fps / 2; i++) s.update(1f / fps);
     if (speed == 0 || input == 0) {
      close(s.rotation, 0, "no turn");
      close(s.x, 0, "no lateral motion");
      check(Math.abs(s.y + speed * .5) < .001, "straight travel");
      continue;
     }
     double angle = Math.toRadians(s.rotation);
     double radius = Math.hypot(s.x, s.y) / (2 * Math.abs(Math.sin(angle / 2)));
     check(Math.abs(radius - (Math.abs(input) == 1 ? 75.39 : 210.97)) < .15, "radius");
     check(Math.signum(angle) == Math.signum(input * speed), "heading sign");
     check(Math.signum(s.x) == Math.signum(input), "turn side");
    }
   }
   Sprite legacy = new Sprite();
   legacy.carMode = true;
   legacy.velocityY = -248;
   legacy.turnRate = 192;
   legacy.steering = 1;
   legacy.update(1f / fps);
   close(legacy.rotation, 192f / fps, "default turnRate");
   legacy.wheelbase = 32;
   legacy.maxSteeringAngle = 0;
   legacy.update(1f / fps);
   close(legacy.rotation, 192f / fps, "zero wheel angle");
   legacy.wheelbase = 0;
   legacy.update(1f / fps);
   close(legacy.rotation, 384f / fps, "restored turnRate");
  }
  System.out.println("Java: " + (checks-failures) + "/" + checks + " passed");
  if (failures > 0) System.exit(1);
 }
}
"""
objc = OBJC.split('int main(void)')[0] + r"""
int main(void) { @autoreleasepool {
 for (int fps = 30; fps <= 120; fps *= 2) {
  for (int v = 0; v < 6; v++) {
   float speed = (float[]){-94, 0, 35, 94, 248, 360}[v];
   for (int n = 0; n < 5; n++) {
    float input = (float[]){-1, -0.375f, 0, 0.375f, 1}[n];
    TGSprite *s = sprite();
    s.carMode = YES;
    s.drag = 0;
    s.wheelbase = 32;
    s.maxSteeringAngle = 23;
    s.steering = input;
    s.velocityY = -speed;
    for (int i = 0; i < fps / 2; i++) [s update:1.f / fps];
    if (speed == 0 || input == 0) {
     closeEnough(s.rotation, 0, "no turn");
     closeEnough(s.x, 0, "no lateral motion");
     check(fabs(s.y + speed * .5) < .001, "straight travel");
     continue;
    }
    double angle = s.rotation * M_PI / 180;
    double radius = hypot(s.x, s.y) / (2 * fabs(sin(angle / 2)));
    check(fabs(radius - (fabsf(input) == 1 ? 75.39 : 210.97)) < .15, "radius");
    check(angle * input * speed > 0, "heading sign");
    check(s.x * input > 0, "turn side");
   }
  }
  TGSprite *legacy = sprite();
  legacy.carMode = YES;
  legacy.velocityY = -248;
  legacy.turnRate = 192;
  legacy.steering = 1;
  [legacy update:1.f / fps];
  closeEnough(legacy.rotation, 192.f / fps, "default turnRate");
  legacy.wheelbase = 32;
  legacy.maxSteeringAngle = 0;
  [legacy update:1.f / fps];
  closeEnough(legacy.rotation, 192.f / fps, "zero wheel angle");
  legacy.wheelbase = 0;
  [legacy update:1.f / fps];
  closeEnough(legacy.rotation, 384.f / fps, "restored turnRate");
 }
 printf("Obj-C: %d/%d passed\n", checks-failures, checks);
 return failures ? 1 : 0;
}}
"""

if __name__ == '__main__':
    raise SystemExit(run(java, objc))
