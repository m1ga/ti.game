"""Exercise both production integrators with identical world units and controls."""
import test_car_traction as fixture
from test_linear_damping import run

cases = r"""
{
 NEW_CAR
 ENABLE
 s.drag = 0; s.throttle = 1; s.enginePower = 275;
 for (int n=0; n<50; n++) {
  IRREGULAR
 }
 check(ABS(s.dynamics.forwardSpeed-275)<.1, "irregular clock");
 s.throttle = 0;
 s.steering = 1;
 s.steeringResponse = 0;
 for(int n=0;n<30;n++) {
  IRREGULAR
  check(HYPOT(s.velocityX,s.velocityY) <= 275.01, "no free cornering energy");
 }
 check(s.dynamics.actualSteering == 1,"immediate steering");
 s.steering = 0;
 s.counterSteerAssist = .5f;
 IRREGULAR
 check(s.dynamics.actualSteering < 0, "countersteer opposes right drift");
 s.counterSteerAssist = 0;
 for(int n=0;n<200;n++) { IRREGULAR }
 check(ABS(s.dynamics.lateralSpeed)<.5, "recovery");
 s.maxSpeed = 0;
 IRREGULAR
 check(HYPOT(s.velocityX,s.velocityY)==0, "zero cap");
}
for (int fps = 30; fps <= 120; fps *= 2) {
 {
  NEW_CAR
  ENABLE
  s.maxSpeed = 650; s.wheelbase = 32; s.maxSteeringAngle = 12;
  s.maxLateralAcceleration = 2362; s.grip = 5;
  s.velocityY = -600; s.velocityX = 30; s.drag = 0;
  s.counterSteerAssist = .25f; s.steeringResponse = 0;
  s.throttle = 0; s.steering = .125f;
  STEP
  check(ABS(s.dynamics.actualSteering - .125) < .0001, "no countersteer for ordinary cornering slip");
 }
 for (int sign = -1; sign <= 1; sign += 2) {
  NEW_CAR
  ENABLE
  s.maxSpeed = 650; s.wheelbase = 32; s.maxSteeringAngle = 6;
  s.maxLateralAcceleration = 2362; s.grip = 5;
  s.velocityY = -600; s.drag = 0; s.throttle = 0;
  s.steering = sign * .5f;
  for (int n = 0; n < fps; n++) { STEP }
  double slipAngle = -sign * s.dynamics.driftAngle;
  check(slipAngle > 4 && slipAngle < 10, "progressive sideslip below saturation");
  check(ABS(HYPOT(s.velocityX,s.velocityY) - 600) < .02, "yaw does not inject energy");
  s.steering = 0;
  for (int n = 0; n < fps; n++) { STEP }
  check(ABS(s.dynamics.driftAngle) < .5, "sideslip clears without oscillation");
 }
 {
  NEW_CAR
  ENABLE
  // Straight-line demand fits. Turning also uses the tire budget.
  s.maxSpeed = 1000; s.drag = 0; s.enginePower = 400;
  s.maxLongitudinalAcceleration = 400; s.maxLateralAcceleration = 400;
  s.tractionControl = true; s.throttle = 1;
  for (int n = 0; n < fps / 2; n++) { STEP }
  check(!s.dynamics.tractionControlActive, "no intervention at rolling limit");
  s.steering = .5f;
  for (int n = 0; n < fps / 4; n++) { STEP }
  check(s.dynamics.effectiveAcceleration < 399 && s.dynamics.tractionControlActive, "combined tire load triggers control");
  check(!s.dynamics.wheelSpinning, "control prevents excess wheel speed");
  s.throttle = 0; STEP
  check(!s.dynamics.tractionControlActive, "coasting");
  s.throttle = -1; STEP
  check(!s.dynamics.tractionControlActive, "braking");
  s.tractionControl = false; s.throttle = 1;
  for (int n = 0; n < fps / 3; n++) { STEP }
  check(!s.dynamics.tractionControlActive && s.dynamics.wheelSpinning, "open throttle without control");
  s.tractionControl = true; s.throttle = 0; STEP
  check(!s.dynamics.tractionControlActive, "lift after wheelspin");
 }
 // Contacts are constant for one update only. A new surface takes effect at once.
 {
  NEW_CAR
  ENABLE
  s.enginePower = 200; s.throttle = 1; s.drag = 0;
  s.wheelContacts = ZERO;
  STEP
  check(ABS(s.dynamics.forwardSpeed)<.001, "zero grip");
  s.wheelContacts = EVEN_CONTACT;
  STEP
  check(s.dynamics.forwardSpeed>0, "drive capacity restored");
  s.wheelContacts = ZERO;
  STEP
  check(ABS(s.dynamics.effectiveAcceleration)<.001, "no cached drive force on ice");
 }
 // With independent brakes, engine upgrades cannot change stopping distance.
 for (int power = 100; power <= 300; power += 200) {
  NEW_CAR
  ENABLE
  s.maxSpeed = 1000; s.drag = 0; s.enginePower = power;
  s.maxLongitudinalAcceleration = 800; s.brakePower = 500;
  s.velocityY = -125; s.throttle = -.5f;
  for (int n = 0; n < fps / 2; n++) { STEP }
  check(ABS(s.velocityY) < .01, "independent proportional braking");
  s.throttle = -1;
  for (int n = 0; n < fps / 2; n++) { STEP }
  check(ABS(s.velocityY - power / 2) < .01, "reverse uses motor");
  s.brakePower = 0;
  s.throttle = 1;
  for (int n = 0; n < fps / 2; n++) { STEP }
  check(ABS(s.velocityY) < .01, "zero brakePower follows engine");
 }
 for (int trial = 0; trial < 8; trial++) {
  NEW_CAR
  ENABLE
  s.maxSpeed = 1000; s.drag = 0; s.throttle = 1;
  s.enginePower = trial == 0 ? 275 : 800;
  s.tractionControl = trial == 2;
  if (trial == 3) s.wheelContacts = ZERO;
  if (trial == 4) s.wheelContacts = LEFT_CONTACT;
  if (trial == 5) s.wheelContacts = RIGHT_CONTACT;
  if (trial == 6) { s.velocityY = -300; s.steering = 1; }
  if (trial == 7) { s.velocityY = -200; s.throttle = -1; }
  for (int i = 0; i < fps; i++) {
   STEP
   check(s.dynamics.tractionUsage <= 1 && s.dynamics.tractionUsage >= 0, "ellipse");
   check(HYPOT(s.velocityX,s.velocityY) <= 1000.001, "finite speed");
   if (i == 0 && trial == 6) check(s.dynamics.actualSteering > 0 && s.dynamics.actualSteering < 1,"progressive turn");
  }
  double u = s.dynamics.forwardSpeed;
  if (trial == 0) check(ABS(u-275)<.1 && !s.dynamics.wheelSpinning, "rolling");
  if (trial == 1) check(u<350 && u>300 && s.dynamics.wheelSpinning, "wheel spin");
  if (trial == 2) check(ABS(u-410)<.1 && s.dynamics.tractionControlActive, "control");
  if (trial == 3) check(ABS(u)<.01,"ice");
  if (trial == 4) check(s.rotation<0,"left");
  if (trial == 5) check(s.rotation>0,"right");
  if (trial == 6) check(ABS(s.dynamics.driftAngle)>1,"sliding");
  if (trial == 7) check(u<0 && u>=-400,"reverse");
  check(ABS(s.dynamics.wheelSpeed)<=1000.001, "wheel limiter");
  PRINT
 }
}
"""
def build(apple):
    zero = ','.join(['@0' if apple else '0']*16)
    step = '[s update:.003f]; [s update:.017f];' if apple else 's.update(.003f); s.update(.017f);'
    fixture.cases = cases.replace('IRREGULAR', step).replace('ENABLE', 's.dynamics = [TGCarDynamics new]; s.steeringResponse=90;' if apple else
                                  's.dynamics = new Sprite.Dynamics(); s.steeringResponse=90;').replace(
        'ZERO', '@['+zero+']' if apple else 'new float[]{'+zero+'}').replace(
        'PRINT', ('printf' if apple else 'System.out.printf') + r'("%d %d %.4f %.4f %.4f %.4f\n",fps,trial,u,s.rotation,s.dynamics.wheelSlip,s.dynamics.driftAngle);')
    return fixture.fixture(fixture.objc if apple else fixture.java, apple)

if __name__ == '__main__':
    raise SystemExit(run(build(False), build(True)))
