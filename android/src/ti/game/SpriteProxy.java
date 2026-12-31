package ti.game;

import android.graphics.Color;

import org.appcelerator.kroll.KrollDict;
import org.appcelerator.kroll.KrollProxy;
import org.appcelerator.kroll.annotations.Kroll;
import org.appcelerator.kroll.common.Log;
import org.appcelerator.titanium.util.TiConvert;

import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

import ti.game.engine.Animation;
import ti.game.engine.Easing;
import ti.game.engine.Path;
import ti.game.engine.Sprite;
import ti.game.engine.SpriteBatch;
import ti.game.engine.Tween;

/**
 * JS-facing sprite. Setting properties writes straight into the native
 * Sprite in the renderer's scene graph — nothing here runs per frame.
 *
 *   var hero = Game.createSprite({
 *       sheet: sheet, x: 100, y: 200, draggable: true,
 *       animations: {
 *           walk: { frames: [0,1,2,3], fps: 12, loop: true },
 *           jump: { frames: [4,5,6], fps: 10, frame: 0 }
 *       }
 *   });
 *   hero.play('walk');
 *
 * Events fired natively: press, tap, release, dragstart, drag, dragend,
 * pinch, rotate, animationcomplete, complete (tween finished), collision,
 * collisionend, land, solidimpact.
 */
@Kroll.proxy(creatableInModule = TiGameModule.class)
public class SpriteProxy extends KrollProxy implements Sprite.SpriteEventListener
{
	private static final String LCAT = "TiGameSprite";

	protected final Sprite sprite;
	private SpriteSheetProxy sheetProxy;
	private String glowColor;
	private String tintColor;

	public SpriteProxy()
	{
		this(new Sprite());
	}

	/** Subclasses (TextProxy) supply their own Sprite specialization. */
	protected SpriteProxy(Sprite sprite)
	{
		super();
		this.sprite = sprite;
		sprite.proxy = this;
		sprite.eventListener = this;
	}

	public Sprite getSprite()
	{
		return sprite;
	}

	@Override
	public void onHasListenersChanged(String event, boolean hasListeners)
	{
		super.onHasListenersChanged(event, hasListeners);
		if ("solidimpact".equals(event)) {
			sprite.setSolidImpactListening(hasListeners);
		}
	}

	@Override
	public void handleCreationDict(KrollDict options)
	{
		super.handleCreationDict(options);

		if (options.containsKey("sheet")) {
			Object value = options.get("sheet");
			if (value instanceof SpriteSheetProxy) {
				setSheet((SpriteSheetProxy) value);
			}
		}
		if (options.containsKey("x")) {
			sprite.x = TiConvert.toFloat(options.get("x"), sprite.x);
		}
		if (options.containsKey("y")) {
			sprite.y = TiConvert.toFloat(options.get("y"), sprite.y);
		}
		if (options.containsKey("width")) {
			sprite.width = TiConvert.toFloat(options.get("width"), sprite.width);
		}
		if (options.containsKey("height")) {
			sprite.height = TiConvert.toFloat(options.get("height"), sprite.height);
		}
		if (options.containsKey("scale")) {
			float s = Values.ratio(options.get("scale"), sprite.scaleX);
			sprite.scaleX = s;
			sprite.scaleY = s;
		}
		if (options.containsKey("scaleX")) {
			sprite.scaleX = Values.ratio(options.get("scaleX"), sprite.scaleX);
		}
		if (options.containsKey("scaleY")) {
			sprite.scaleY = Values.ratio(options.get("scaleY"), sprite.scaleY);
		}
		if (options.containsKey("rotation")) {
			sprite.rotation = TiConvert.toFloat(options.get("rotation"), sprite.rotation);
		}
		if (options.containsKey("anchorX")) {
			sprite.anchorX = Values.anchorX(options.get("anchorX"), sprite.anchorX);
		}
		if (options.containsKey("anchorY")) {
			sprite.anchorY = Values.anchorY(options.get("anchorY"), sprite.anchorY);
		}
		// Va despues de los dos sueltos, para que el preset gane si llegan los
		// tres. `anchor: "bottom-left"` es lo que hace legible lo que hoy se
		// escribe `anchorX: 0, anchorY: 1`.
		if (options.containsKey("anchor")) {
			float[] anchor = Values.anchor(options.get("anchor"));
			if (anchor != null) {
				sprite.anchorX = anchor[0];
				sprite.anchorY = anchor[1];
			}
		}
		if (options.containsKey("opacity")) {
			sprite.opacity = Values.ratio(options.get("opacity"), sprite.opacity);
		}
		if (options.containsKey("tintColor")) {
			setTintColor(TiConvert.toString(options.get("tintColor")));
		}
		if (options.containsKey("blend")) {
			setBlend(TiConvert.toString(options.get("blend")));
		}
		if (options.containsKey("glowColor")) {
			setGlowColor(TiConvert.toString(options.get("glowColor")));
		}
		if (options.containsKey("glowBlur")) {
			sprite.glowBlur = TiConvert.toFloat(options.get("glowBlur"), sprite.glowBlur);
		}
		if (options.containsKey("glowOpacity")) {
			sprite.glowOpacity = Values.ratio(options.get("glowOpacity"), sprite.glowOpacity);
		}
		if (options.containsKey("visible")) {
			sprite.visible = TiConvert.toBoolean(options.get("visible"), true);
		}
		if (options.containsKey("pixelSnap")) {
			sprite.pixelSnap = TiConvert.toBoolean(options.get("pixelSnap"), false);
		}
		if (options.containsKey("screenFixed")) {
			sprite.screenFixed = TiConvert.toBoolean(options.get("screenFixed"), false);
		}
		if (options.containsKey("scrollFactor")) {
			sprite.scrollFactor = Values.ratio(options.get("scrollFactor"), sprite.scrollFactor);
		}
		if (options.containsKey("zIndex")) {
			sprite.zIndex = TiConvert.toInt(options.get("zIndex"), sprite.zIndex);
		}
		if (options.containsKey("frame")) {
			sprite.frame = TiConvert.toInt(options.get("frame"), sprite.frame);
		}
		if (options.containsKey("draggable")) {
			sprite.draggable = TiConvert.toBoolean(options.get("draggable"), false);
		}
		if (options.containsKey("pinchable")) {
			sprite.pinchable = TiConvert.toBoolean(options.get("pinchable"), false);
		}
		if (options.containsKey("rotatable")) {
			sprite.rotatable = TiConvert.toBoolean(options.get("rotatable"), false);
		}
		if (options.containsKey("touchEnabled")) {
			sprite.touchEnabled = TiConvert.toBoolean(options.get("touchEnabled"), true);
		}
		if (options.containsKey("tileRepeat")) {
			setTileRepeat(options.get("tileRepeat"));
		}
		if (options.containsKey("flipX")) {
			sprite.flipX = TiConvert.toBoolean(options.get("flipX"), false);
		}
		if (options.containsKey("flipY")) {
			sprite.flipY = TiConvert.toBoolean(options.get("flipY"), false);
		}
		if (options.containsKey("animations")) {
			parseAnimations(options.get("animations"));
		}
		if (options.containsKey("velocityX")) {
			sprite.velocityX = TiConvert.toFloat(options.get("velocityX"), sprite.velocityX);
		}
		if (options.containsKey("velocityY")) {
			sprite.velocityY = TiConvert.toFloat(options.get("velocityY"), sprite.velocityY);
		}
		if (options.containsKey("gravity")) {
			sprite.gravity = TiConvert.toFloat(options.get("gravity"), sprite.gravity);
		}
		if (options.containsKey("gravityX")) {
			sprite.gravityX = TiConvert.toFloat(options.get("gravityX"), sprite.gravityX);
		}
		if (options.containsKey("wrapX")) {
			sprite.wrapX = TiConvert.toFloat(options.get("wrapX"), sprite.wrapX);
		}
		if (options.containsKey("wrapShift")) {
			sprite.wrapShift = TiConvert.toFloat(options.get("wrapShift"), sprite.wrapShift);
		}
		if (options.containsKey("hitboxScale")) {
			sprite.hitboxScale = Values.ratio(options.get("hitboxScale"), sprite.hitboxScale);
		}
		if (options.containsKey("hitboxScaleX")) {
			sprite.hitboxScaleX = Values.ratio(options.get("hitboxScaleX"), sprite.hitboxScaleX);
		}
		if (options.containsKey("hitboxScaleY")) {
			sprite.hitboxScaleY = Values.ratio(options.get("hitboxScaleY"), sprite.hitboxScaleY);
		}
		if (options.containsKey("hitboxShape")) {
			setHitboxShape(TiConvert.toString(options.get("hitboxShape")));
		}
		if (options.containsKey("swept")) {
			sprite.swept = TiConvert.toBoolean(options.get("swept"), false);
		}
		if (options.containsKey("debug")) {
			sprite.debug = TiConvert.toBoolean(options.get("debug"), false);
		}
		if (options.containsKey("collisionGroup")) {
			sprite.collisionGroup = TiConvert.toString(options.get("collisionGroup"));
		}
		if (options.containsKey("collidesWith")) {
			setCollidesWith(options.get("collidesWith"));
		}
		if (options.containsKey("solidWith")) {
			setSolidWith(options.get("solidWith"));
		}
		if (options.containsKey("oneWay")) {
			sprite.oneWay = TiConvert.toBoolean(options.get("oneWay"), false);
		}
		if (options.containsKey("solidMode")) {
			sprite.solidMode = solidModeFromString(TiConvert.toString(options.get("solidMode")));
		}
		if (options.containsKey("linearDamping")) {
			sprite.linearDamping = Math.max(0f,
				TiConvert.toFloat(options.get("linearDamping"), sprite.linearDamping));
		}
		if (options.containsKey("carryRiders")) {
			sprite.carryRiders = TiConvert.toBoolean(options.get("carryRiders"), true);
		}
		if (options.containsKey("restitution")) {
			sprite.restitution = Values.ratio(options.get("restitution"), sprite.restitution);
		}
		if (options.containsKey("mass")) {
			setMass(TiConvert.toFloat(options.get("mass"), sprite.mass));
		}
		if (options.containsKey("maxFallSpeed")) {
			sprite.maxFallSpeed = Math.max(0f,
				TiConvert.toFloat(options.get("maxFallSpeed"), sprite.maxFallSpeed));
		}
		if (options.containsKey("wallSlideSpeed")) {
			sprite.wallSlideSpeed = Math.max(0f,
				TiConvert.toFloat(options.get("wallSlideSpeed"), sprite.wallSlideSpeed));
		}
		if (options.containsKey("impactThreshold")) {
			sprite.impactThreshold = Math.max(0f,
				TiConvert.toFloat(options.get("impactThreshold"), 40f));
		}
		if (options.containsKey("carPhysics")) setCarPhysics(String.valueOf(options.get("carPhysics")));
		if (options.containsKey("maxLongitudinalAcceleration")) setMaxLongitudinalAcceleration(options.get("maxLongitudinalAcceleration"));
		if (options.containsKey("brakePower")) setBrakePower(options.get("brakePower"));
		if (options.containsKey("steeringResponse")) setSteeringResponse(options.get("steeringResponse"));
		if (options.containsKey("tractionControl")) setTractionControl(TiConvert.toBoolean(options.get("tractionControl"), false));
		if (options.containsKey("counterSteerAssist")) setCounterSteerAssist(options.get("counterSteerAssist"));
		if (options.containsKey("carMode")) {
			sprite.carMode = TiConvert.toBoolean(options.get("carMode"), false);
		}
		if (options.containsKey("wheelContacts")) setWheelContacts(options.get("wheelContacts"));
		if (options.containsKey("gearSpeeds")) {
			setGearSpeeds(options.get("gearSpeeds"));
		}
		if (options.containsKey("enginePower")) {
			sprite.enginePower = TiConvert.toFloat(options.get("enginePower"), sprite.enginePower);
		}
		if (options.containsKey("maxSpeed")) {
			sprite.maxSpeed = TiConvert.toFloat(options.get("maxSpeed"), sprite.maxSpeed);
		}
		if (options.containsKey("turnRate")) {
			sprite.turnRate = TiConvert.toFloat(options.get("turnRate"), sprite.turnRate);
		}
		if (options.containsKey("wheelbase")) {
			setWheelbase(options.get("wheelbase"));
		}
		if (options.containsKey("maxSteeringAngle")) {
			setMaxSteeringAngle(options.get("maxSteeringAngle"));
		}
		if (options.containsKey("maxLateralAcceleration")) {
			setMaxLateralAcceleration(options.get("maxLateralAcceleration"));
		}
		if (options.containsKey("grip")) {
			sprite.grip = TiConvert.toFloat(options.get("grip"), sprite.grip);
		}
		if (options.containsKey("drag")) {
			sprite.drag = TiConvert.toFloat(options.get("drag"), sprite.drag);
		}
		if (options.containsKey("ySort")) {
			sprite.ySort = TiConvert.toBoolean(options.get("ySort"), false);
		}
		if (options.containsKey("angularVelocity")) {
			sprite.angularVelocity =
				TiConvert.toFloat(options.get("angularVelocity"), sprite.angularVelocity);
		}
		if (options.containsKey("thrust")) {
			sprite.thrust = TiConvert.toFloat(options.get("thrust"), sprite.thrust);
		}
		if (options.containsKey("wrapAround")) {
			sprite.wrapAround = TiConvert.toBoolean(options.get("wrapAround"), false);
		}
		if (options.containsKey("wrapWorldX")) {
			sprite.wrapWorldX = TiConvert.toBoolean(options.get("wrapWorldX"), false);
		}
		if (options.containsKey("idleAnimation")) {
			sprite.idleAnimation = TiConvert.toBoolean(options.get("idleAnimation"), false);
		}
		if (options.containsKey("idleRotation")) {
			sprite.idleRotation = TiConvert.toFloat(options.get("idleRotation"), sprite.idleRotation);
		}
		if (options.containsKey("idleMovement")) {
			sprite.idleMovement = TiConvert.toFloat(options.get("idleMovement"), sprite.idleMovement);
		}
		if (options.containsKey("idleSpeed")) {
			sprite.idleSpeed = TiConvert.toFloat(options.get("idleSpeed"), sprite.idleSpeed);
		}
		if (options.containsKey("skidMarks")) {
			sprite.skidMarks = TiConvert.toBoolean(options.get("skidMarks"), false);
		}
		if (options.containsKey("skidThreshold")) {
			sprite.skidThreshold = TiConvert.toFloat(options.get("skidThreshold"), sprite.skidThreshold);
		}
		if (options.containsKey("throttle")) {
			setThrottle(options.get("throttle"));
		}
		if (options.containsKey("steering")) {
			setSteering(options.get("steering"));
		}
	}

	@SuppressWarnings("unchecked")
	private void parseAnimations(Object value)
	{
		if (!(value instanceof Map)) {
			return;
		}
		for (Map.Entry<String, Object> entry : ((Map<String, Object>) value).entrySet()) {
			if (!(entry.getValue() instanceof Map)) {
				continue;
			}
			Map<String, Object> def = (Map<String, Object>) entry.getValue();
			Object framesValue = def.get("frames");
			if (!(framesValue instanceof Object[])) {
				Log.w(LCAT, "Animation '" + entry.getKey() + "' has no frames array; skipped");
				continue;
			}
			Object[] rawFrames = (Object[]) framesValue;
			int[] frames = new int[rawFrames.length];
			for (int i = 0; i < rawFrames.length; i++) {
				frames[i] = TiConvert.toInt(rawFrames[i], 0);
			}
			// default-tolerant parses: a present key holding undefined must
			// not throw out of createSprite
			float fps = TiConvert.toFloat(def.get("fps"), 12f);
			boolean loop = TiConvert.toBoolean(def.get("loop"), false);
			int endFrame = TiConvert.toInt(def.get("frame"), -1);
			sprite.addAnimation(entry.getKey(), new Animation(entry.getKey(), frames, fps, loop, endFrame));
		}
	}

	// --- Sheet -----------------------------------------------------------

	// Declared as Object: Kroll passes a mistyped JS value (a string, a
	// plain object) straight into a typed parameter, which aborts in JNI
	// instead of raising a JS error — instanceof turns it into a no-op.
	@Kroll.setProperty
	public void setSheet(Object value)
	{
		SpriteSheetProxy proxy = (value instanceof SpriteSheetProxy) ? (SpriteSheetProxy) value : null;
		sheetProxy = proxy;
		sprite.sheet = (proxy != null) ? proxy.getSheet() : null;
	}

	@Kroll.getProperty
	public SpriteSheetProxy getSheet()
	{
		return sheetProxy;
	}

	// --- Transform properties (live values, updated by drags/tweens) -----

	@Kroll.getProperty
	public float getX()
	{
		return sprite.x;
	}

	@Kroll.setProperty
	public void setX(float value)
	{
		sprite.x = value;
	}

	@Kroll.getProperty
	public float getY()
	{
		return sprite.y;
	}

	@Kroll.setProperty
	public void setY(float value)
	{
		sprite.y = value;
	}

	@Kroll.getProperty
	public float getWidth()
	{
		return sprite.drawWidth();
	}

	@Kroll.setProperty
	public void setWidth(float value)
	{
		sprite.width = value;
	}

	@Kroll.getProperty
	public float getHeight()
	{
		return sprite.drawHeight();
	}

	@Kroll.setProperty
	public void setHeight(float value)
	{
		sprite.height = value;
	}

	@Kroll.getProperty
	public float getScaleX()
	{
		return sprite.scaleX;
	}

	@Kroll.setProperty
	public void setScaleX(Object value)
	{
		sprite.scaleX = Values.ratio(value, sprite.scaleX);
	}

	@Kroll.getProperty
	public float getScaleY()
	{
		return sprite.scaleY;
	}

	@Kroll.setProperty
	public void setScaleY(Object value)
	{
		sprite.scaleY = Values.ratio(value, sprite.scaleY);
	}

	@Kroll.setProperty
	public void setScale(Object value)
	{
		float scale = Values.ratio(value, sprite.scaleX);
		sprite.scaleX = scale;
		sprite.scaleY = scale;
	}

	@Kroll.getProperty
	public float getScale()
	{
		return sprite.scaleX;
	}

	@Kroll.getProperty
	public float getRotation()
	{
		return sprite.rotation;
	}

	@Kroll.setProperty
	public void setRotation(float value)
	{
		sprite.rotation = value;
	}

	@Kroll.getProperty
	public float getAnchorX()
	{
		return sprite.anchorX;
	}

	@Kroll.setProperty
	public void setAnchorX(Object value)
	{
		sprite.anchorX = Values.anchorX(value, sprite.anchorX);
	}

	@Kroll.getProperty
	public float getAnchorY()
	{
		return sprite.anchorY;
	}

	@Kroll.setProperty
	public void setAnchorY(Object value)
	{
		sprite.anchorY = Values.anchorY(value, sprite.anchorY);
	}

	/**
	 * Both anchors at once, by name: `anchor: "bottom-left"`. Accepts the nine
	 * corners and edges. Reading it back gives the preset the sprite is on, or
	 * `"custom"` when its anchors are somewhere else.
	 */
	@Kroll.getProperty
	public String getAnchor()
	{
		return Values.anchorName(sprite.anchorX, sprite.anchorY);
	}

	@Kroll.setProperty
	public void setAnchor(Object value)
	{
		float[] anchor = Values.anchor(value);
		if (anchor != null) {
			sprite.anchorX = anchor[0];
			sprite.anchorY = anchor[1];
		}
	}

	@Kroll.getProperty
	public float getOpacity()
	{
		return sprite.opacity;
	}

	@Kroll.setProperty
	public void setOpacity(Object value)
	{
		sprite.opacity = Values.ratio(value, sprite.opacity);
	}

	/** Multiplies the frame's colors, e.g. '#ff5252'; null/white = unchanged. */
	@Kroll.setProperty
	public void setTintColor(String value)
	{
		tintColor = value;
		if (value == null) {
			sprite.tintR = 1f;
			sprite.tintG = 1f;
			sprite.tintB = 1f;
			return;
		}
		try {
			int color = Color.parseColor(expandShortHex(value));
			sprite.tintR = Color.red(color) / 255f;
			sprite.tintG = Color.green(color) / 255f;
			sprite.tintB = Color.blue(color) / 255f;
		} catch (IllegalArgumentException e) {
			// keep previous color
		}
	}

	@Kroll.getProperty
	public String getTintColor()
	{
		return tintColor;
	}

	/** 'add' brightens the backdrop instead of covering it (glows,
	 *  lasers, fire), 'multiply' darkens it (shadows, stains), 'screen'
	 *  lightens it softly without blowing out to white (fog, soft
	 *  light); anything else = normal alpha blending. */
	@Kroll.setProperty
	public void setBlend(String value)
	{
		sprite.blendMode = SpriteBatch.blendModeFromString(value);
	}

	@Kroll.getProperty
	public String getBlend()
	{
		return SpriteBatch.blendModeName(sprite.blendMode);
	}

	/** Damage/invincibility flash: fills the sprite's silhouette with
	 *  `color` (default white) and fades it out over `duration` ms
	 *  (default 150). Runs natively; calling again restarts it. */
	@Kroll.method
	public void flash(@Kroll.argument(optional = true) String color,
					  @Kroll.argument(optional = true) Object duration)
	{
		float r = 1f;
		float g = 1f;
		float b = 1f;
		if (color != null) {
			try {
				int parsed = Color.parseColor(expandShortHex(color));
				r = Color.red(parsed) / 255f;
				g = Color.green(parsed) / 255f;
				b = Color.blue(parsed) / 255f;
			} catch (IllegalArgumentException e) {
				// keep white
			}
		}
		sprite.flashR = r;
		sprite.flashG = g;
		sprite.flashB = b;
		float seconds = TiConvert.toFloat(duration, 150f) / 1000f;
		sprite.flashDuration = seconds;
		sprite.flashRemaining = seconds;
	}

	/** Glow tint, e.g. '#ffd54a'; visible once glowBlur > 0. */
	@Kroll.setProperty
	public void setGlowColor(String value)
	{
		glowColor = value;
		if (value == null) {
			sprite.glowR = 1f;
			sprite.glowG = 1f;
			sprite.glowB = 1f;
			return;
		}
		try {
			int color = Color.parseColor(expandShortHex(value));
			sprite.glowR = Color.red(color) / 255f;
			sprite.glowG = Color.green(color) / 255f;
			sprite.glowB = Color.blue(color) / 255f;
		} catch (IllegalArgumentException e) {
			// keep previous color
		}
	}

	@Kroll.getProperty
	public String getGlowColor()
	{
		return glowColor;
	}

	/** Color.parseColor can't handle Titanium's '#rgb' shorthand. */
	private static String expandShortHex(String value)
	{
		if (value.length() == 4 && value.charAt(0) == '#') {
			return new String(new char[] {
				'#',
				value.charAt(1), value.charAt(1),
				value.charAt(2), value.charAt(2),
				value.charAt(3), value.charAt(3)
			});
		}
		return value;
	}

	/** Glow blur radius in px; 0 = no glow. */
	@Kroll.getProperty
	public float getGlowBlur()
	{
		return sprite.glowBlur;
	}

	@Kroll.setProperty
	public void setGlowBlur(float value)
	{
		sprite.glowBlur = value;
	}

	/** Halo strength 0..1 (fade the glow without touching the blur). */
	@Kroll.getProperty
	public float getGlowOpacity()
	{
		return sprite.glowOpacity;
	}

	@Kroll.setProperty
	public void setGlowOpacity(Object value)
	{
		sprite.glowOpacity = Values.ratio(value, sprite.glowOpacity);
	}

	@Kroll.getProperty
	public boolean getVisible()
	{
		return sprite.visible;
	}

	@Kroll.setProperty
	public void setVisible(boolean value)
	{
		sprite.visible = value;
	}

	@Kroll.getProperty
	public boolean getPixelSnap()
	{
		return sprite.pixelSnap;
	}

	@Kroll.setProperty
	public void setPixelSnap(boolean value)
	{
		sprite.pixelSnap = value;
	}

	/** true = (x, y) are surface coordinates and the sprite ignores camera
	 *  position, zoom and shake — HUD scores, buttons, overlays. */
	@Kroll.getProperty
	public boolean getScreenFixed()
	{
		return sprite.screenFixed;
	}

	@Kroll.setProperty
	public void setScreenFixed(boolean value)
	{
		sprite.screenFixed = value;
	}

	/** Parallax: how much camera travel moves this sprite — 1 = normal,
	 *  0.5 = half-speed background layer, 0 = pinned to the view (but
	 *  still zooming, unlike screenFixed). Rendering and touch only;
	 *  x/y, physics and collisions stay in world coordinates. */
	@Kroll.getProperty
	public float getScrollFactor()
	{
		return sprite.scrollFactor;
	}

	@Kroll.setProperty
	public void setScrollFactor(Object value)
	{
		sprite.scrollFactor = Values.ratio(value, sprite.scrollFactor);
	}

	@Kroll.getProperty
	public int getZIndex()
	{
		return sprite.zIndex;
	}

	@Kroll.setProperty
	public void setZIndex(int value)
	{
		sprite.zIndex = value;
		if (sprite.scene != null) {
			sprite.scene.markZOrderDirty();
		}
	}

	@Kroll.getProperty
	public boolean getYSort()
	{
		return sprite.ySort;
	}

	@Kroll.setProperty
	public void setYSort(boolean value)
	{
		sprite.ySort = value;
		if (sprite.scene != null) {
			sprite.scene.recomputeYSort();
		}
	}

	@Kroll.getProperty
	public int getFrame()
	{
		return sprite.frame;
	}

	@Kroll.setProperty
	public void setFrame(int value)
	{
		sprite.stop();
		sprite.frame = value;
	}

	// --- Interaction flags ------------------------------------------------

	@Kroll.getProperty
	public boolean getDraggable()
	{
		return sprite.draggable;
	}

	@Kroll.setProperty
	public void setDraggable(boolean value)
	{
		sprite.draggable = value;
	}

	@Kroll.getProperty
	public boolean getPinchable()
	{
		return sprite.pinchable;
	}

	@Kroll.setProperty
	public void setPinchable(boolean value)
	{
		sprite.pinchable = value;
	}

	@Kroll.getProperty
	public boolean getRotatable()
	{
		return sprite.rotatable;
	}

	@Kroll.setProperty
	public void setRotatable(boolean value)
	{
		sprite.rotatable = value;
	}

	/** false = touches pass through to sprites underneath. */
	@Kroll.getProperty
	public boolean getTouchEnabled()
	{
		return sprite.touchEnabled;
	}

	@Kroll.setProperty
	public void setTouchEnabled(boolean value)
	{
		sprite.touchEnabled = value;
	}

	/**
	 * Tile the frame at its native size instead of stretching it across
	 * the sprite: true = both axes, 'x' / 'y' = one axis. The sheet needs
	 * `repeat: true` (GL_REPEAT wrap; power-of-two texture on ES 2.0) and
	 * a frame that spans the whole texture.
	 */
	@Kroll.setProperty
	public void setTileRepeat(Object value)
	{
		if (value instanceof String) {
			sprite.tileRepeatX = "x".equals(value);
			sprite.tileRepeatY = "y".equals(value);
		} else {
			boolean both = TiConvert.toBoolean(value, false);
			sprite.tileRepeatX = both;
			sprite.tileRepeatY = both;
		}
	}

	/** Mirror the frame horizontally (face left/right) — render-only, the
	 *  transform, physics and hit testing are unaffected. */
	@Kroll.getProperty
	public boolean getFlipX()
	{
		return sprite.flipX;
	}

	@Kroll.setProperty
	public void setFlipX(boolean value)
	{
		sprite.flipX = value;
	}

	/** Mirror the frame vertically (upside down) — render-only. */
	@Kroll.getProperty
	public boolean getFlipY()
	{
		return sprite.flipY;
	}

	@Kroll.setProperty
	public void setFlipY(boolean value)
	{
		sprite.flipY = value;
	}

	@Kroll.getProperty
	public Object getTileRepeat()
	{
		if (sprite.tileRepeatX && sprite.tileRepeatY) {
			return true;
		}
		if (sprite.tileRepeatX) {
			return "x";
		}
		if (sprite.tileRepeatY) {
			return "y";
		}
		return false;
	}

	// --- Physics ----------------------------------------------------------

	@Kroll.getProperty
	public float getVelocityX()
	{
		return sprite.velocityX;
	}

	@Kroll.setProperty
	public void setVelocityX(float value)
	{
		sprite.velocityX = value;
	}

	@Kroll.getProperty
	public float getVelocityY()
	{
		return sprite.velocityY;
	}

	@Kroll.setProperty
	public void setVelocityY(float value)
	{
		sprite.velocityY = value;
	}

	@Kroll.getProperty
	public float getGravity()
	{
		return sprite.gravity;
	}

	@Kroll.setProperty
	public void setGravity(float value)
	{
		sprite.gravity = value;
	}

	/** Horizontal acceleration in px/s² (wind, conveyors). `gravity` stays
	 *  the vertical one — this is its sibling, not half of a vector. */
	@Kroll.getProperty
	public float getGravityX()
	{
		return sprite.gravityX;
	}

	@Kroll.setProperty
	public void setGravityX(float value)
	{
		sprite.gravityX = value;
	}

	@Kroll.getProperty
	public float getWrapX()
	{
		return sprite.wrapX;
	}

	@Kroll.setProperty
	public void setWrapX(float value)
	{
		sprite.wrapX = value;
	}

	@Kroll.getProperty
	public float getWrapShift()
	{
		return sprite.wrapShift;
	}

	@Kroll.setProperty
	public void setWrapShift(float value)
	{
		sprite.wrapShift = value;
	}

	// --- Newtonian flight (Asteroids-style) -------------------------------

	@Kroll.getProperty
	public float getAngularVelocity()
	{
		return sprite.angularVelocity;
	}

	@Kroll.setProperty
	public void setAngularVelocity(float value)
	{
		sprite.angularVelocity = value;
	}

	@Kroll.getProperty
	public float getThrust()
	{
		return sprite.thrust;
	}

	@Kroll.setProperty
	public void setThrust(float value)
	{
		sprite.thrust = value;
	}

	@Kroll.getProperty
	public boolean getWrapAround()
	{
		return sprite.wrapAround;
	}

	@Kroll.setProperty
	public void setWrapAround(boolean value)
	{
		sprite.wrapAround = value;
	}

	@Kroll.getProperty
	public boolean getWrapWorldX()
	{
		return sprite.wrapWorldX;
	}

	@Kroll.setProperty
	public void setWrapWorldX(boolean value)
	{
		sprite.wrapWorldX = value;
	}

	// --- Car physics (top-down driving) -----------------------------------

	@Kroll.getProperty
	public String getCarPhysics()
	{
		return sprite.dynamics == null ? "classic" : "dynamic";
	}

	@Kroll.setProperty
	public void setCarPhysics(String value)
	{
		if ("dynamic".equals(value) && sprite.dynamics == null) sprite.dynamics = new Sprite.Dynamics();
		if ("classic".equals(value)) sprite.dynamics = null;
	}

	@Kroll.getProperty
	public float getMaxLongitudinalAcceleration()
	{
		return sprite.maxLongitudinalAcceleration;
	}

	@Kroll.setProperty
	public void setMaxLongitudinalAcceleration(Object value)
	{
		if (!(value instanceof Number)) return;
		float n = ((Number)value).floatValue();
		if (Float.isFinite(n) && n >= 0) sprite.maxLongitudinalAcceleration = n;
	}

	@Kroll.getProperty
	public float getBrakePower()
	{
		return sprite.brakePower;
	}

	@Kroll.setProperty
	public void setBrakePower(Object value)
	{
		if (!(value instanceof Number)) return;
		float n = ((Number)value).floatValue();
		if (Float.isFinite(n) && n >= 0) sprite.brakePower = n;
	}

	@Kroll.getProperty
	public float getSteeringResponse()
	{
		return sprite.steeringResponse;
	}

	@Kroll.setProperty
	public void setSteeringResponse(Object value)
	{
		if (!(value instanceof Number)) return;
		float n = ((Number)value).floatValue();
		if (Float.isFinite(n) && n >= 0) sprite.steeringResponse = n;
	}

	@Kroll.getProperty
	public boolean getTractionControl()
	{
		return sprite.tractionControl;
	}

	@Kroll.setProperty
	public void setTractionControl(boolean value)
	{
		sprite.tractionControl = value;
	}

	@Kroll.getProperty
	public float getCounterSteerAssist()
	{
		return sprite.counterSteerAssist;
	}

	@Kroll.setProperty
	public void setCounterSteerAssist(Object value)
	{
		if (!(value instanceof Number)) return;
		float n = ((Number)value).floatValue();
		if (Float.isFinite(n) && n >= 0 && n <= 1) sprite.counterSteerAssist = n;
	}

	@Kroll.getProperty
	public float getForwardSpeed()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.forwardSpeed : 0;
	}

	@Kroll.getProperty
	public float getLateralSpeed()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.lateralSpeed : 0;
	}

	@Kroll.getProperty
	public float getWheelSpeed()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.wheelSpeed : 0;
	}

	@Kroll.getProperty
	public float getWheelSlip()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.wheelSlip : 0;
	}

	@Kroll.getProperty
	public float getDriftAngle()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.driftAngle : 0;
	}

	@Kroll.getProperty
	public float getTractionUsage()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.tractionUsage : 0;
	}

	@Kroll.getProperty
	public float getEffectiveAcceleration()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.effectiveAcceleration : 0;
	}

	@Kroll.getProperty
	public float getActualSteering()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.actualSteering : 0;
	}

	@Kroll.getProperty
	public boolean getWheelSpinning()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.wheelSpinning : false;
	}

	@Kroll.getProperty
	public boolean getTractionControlActive()
	{
		Sprite.Dynamics d = sprite.dynamics;
		return sprite.carMode && d != null ? d.tractionControlActive : false;
	}

	@Kroll.getProperty
	public boolean getCarMode()
	{
		return sprite.carMode;
	}

	@Kroll.setProperty
	public void setCarMode(boolean value)
	{
		sprite.carMode = value;
		if (!value) {
			if (sprite.dynamics != null) sprite.dynamics = new Sprite.Dynamics();
			sprite.gear = 0;
			sprite.engineRpm = sprite.gearSpeeds == null ? 0 : 900;
		}
	}

	@Kroll.setProperty
	public void setWheelContacts(Object value)
	{
		if (!(value instanceof Object[])) return;
		Object[] input = (Object[]) value;
		if (input.length != 16 && input.length != 0) return;
		float[] contacts = new float[input.length];
		for (int n = 0; n < input.length; n++) {
			if (!(input[n] instanceof Number)) return;
			float f = ((Number) input[n]).floatValue();
			if (!Float.isFinite(f) || f < 0 || f > 10) return;
			contacts[n] = f;
		}
		sprite.wheelContacts = contacts.length == 0 ? null : contacts;
	}

	@Kroll.getProperty
	public Object[] getWheelContacts()
	{
		float[] values = sprite.wheelContacts;
		Object[] result = new Object[values == null ? 0 : values.length];
		for (int n = 0; n < result.length; n++) result[n] = values[n];
		return result;
	}

	@Kroll.setProperty
	public void setGearSpeeds(Object value)
	{
		if (!(value instanceof Object[])) {
			return;
		}
		Object[] input = (Object[]) value;
		float[] speeds = new float[input.length];
		float previous = 0f;
		for (int i = 0; i < input.length; i++) {
			if (!(input[i] instanceof Number)) {
				return;
			}
			float speed = ((Number) input[i]).floatValue();
			if (!Float.isFinite(speed) || speed <= previous) {
				return;
			}
			speeds[i] = speed;
			previous = speed;
		}
		sprite.gearSpeeds = speeds.length == 0 ? null : speeds;
		sprite.gear = 0;
		sprite.engineRpm = speeds.length == 0 ? 0 : 900;
	}

	@Kroll.getProperty
	public Object[] getGearSpeeds()
	{
		float[] speeds = sprite.gearSpeeds;
		Object[] result = new Object[speeds == null ? 0 : speeds.length];
		for (int i = 0; i < result.length; i++) {
			result[i] = speeds[i];
		}
		return result;
	}

	@Kroll.getProperty
	public int getGear()
	{
		return sprite.carMode && sprite.gearSpeeds != null ? sprite.gear : 0;
	}

	@Kroll.getProperty
	public int getEngineRpm()
	{
		return sprite.carMode && sprite.gearSpeeds != null ? sprite.engineRpm : 0;
	}

	@Kroll.getProperty
	public float getThrottle()
	{
		return sprite.throttle;
	}

	@Kroll.setProperty
	public void setThrottle(Object value)
	{
		sprite.throttle = Values.ratio(value, sprite.throttle);
	}

	@Kroll.getProperty
	public float getSteering()
	{
		return sprite.steering;
	}

	@Kroll.setProperty
	public void setSteering(Object value)
	{
		sprite.steering = Values.ratio(value, sprite.steering);
	}

	@Kroll.getProperty
	public float getEnginePower()
	{
		return sprite.enginePower;
	}

	@Kroll.setProperty
	public void setEnginePower(float value)
	{
		sprite.enginePower = value;
	}

	@Kroll.getProperty
	public float getMaxSpeed()
	{
		return sprite.maxSpeed;
	}

	@Kroll.setProperty
	public void setMaxSpeed(float value)
	{
		sprite.maxSpeed = value;
	}

	@Kroll.getProperty
	public float getTurnRate()
	{
		return sprite.turnRate;
	}

	@Kroll.setProperty
	public void setTurnRate(float value)
	{
		sprite.turnRate = value;
	}

	@Kroll.getProperty
	public float getWheelbase()
	{
		return sprite.wheelbase;
	}

	@Kroll.setProperty
	public void setWheelbase(Object value)
	{
		if (value instanceof Number) {
			float base = ((Number) value).floatValue();
			if (Float.isFinite(base) && base >= 0f) {
				sprite.wheelbase = base;
			}
		}
	}

	@Kroll.getProperty
	public float getMaxSteeringAngle()
	{
		return sprite.maxSteeringAngle;
	}

	@Kroll.setProperty
	public void setMaxSteeringAngle(Object value)
	{
		if (value instanceof Number) {
			float angle = ((Number) value).floatValue();
			if (angle >= 0f && angle < 90f) {
				sprite.maxSteeringAngle = angle;
			}
		}
	}

	@Kroll.getProperty
	public float getMaxLateralAcceleration()
	{
		return sprite.maxLateralAcceleration;
	}

	@Kroll.setProperty
	public void setMaxLateralAcceleration(Object value)
	{
		if (value instanceof Number) {
			float limit = ((Number) value).floatValue();
			if (Float.isFinite(limit) && limit >= 0f) {
				sprite.maxLateralAcceleration = limit;
			}
		}
	}

	@Kroll.getProperty
	public float getGrip()
	{
		return sprite.grip;
	}

	@Kroll.setProperty
	public void setGrip(float value)
	{
		sprite.grip = value;
	}

	@Kroll.getProperty
	public float getDrag()
	{
		return sprite.drag;
	}

	@Kroll.setProperty
	public void setDrag(float value)
	{
		sprite.drag = value;
	}

	@Kroll.getProperty
	public boolean getSkidMarks()
	{
		return sprite.skidMarks;
	}

	@Kroll.setProperty
	public void setSkidMarks(boolean value)
	{
		sprite.skidMarks = value;
	}

	@Kroll.getProperty
	public float getSkidThreshold()
	{
		return sprite.skidThreshold;
	}

	@Kroll.setProperty
	public void setSkidThreshold(float value)
	{
		sprite.skidThreshold = value;
	}

	/** True while lateral speed exceeds the skid threshold (read-only). */
	@Kroll.getProperty
	public boolean getDrifting()
	{
		return sprite.drifting;
	}

	// --- Collision --------------------------------------------------------

	@Kroll.getProperty
	public float getHitboxScale()
	{
		return sprite.hitboxScale;
	}

	@Kroll.setProperty
	public void setHitboxScale(Object value)
	{
		sprite.hitboxScale = Values.ratio(value, sprite.hitboxScale);
	}

	/**
	 * Per-axis corrections multiplied on top of hitboxScale (default 1), for
	 * art whose useful part fills its frame by a different fraction on each
	 * axis. Ignored by circle hitboxes, which have no axes.
	 */
	@Kroll.getProperty
	public float getHitboxScaleX()
	{
		return sprite.hitboxScaleX;
	}

	@Kroll.setProperty
	public void setHitboxScaleX(Object value)
	{
		sprite.hitboxScaleX = Values.ratio(value, sprite.hitboxScaleX);
	}

	@Kroll.getProperty
	public float getHitboxScaleY()
	{
		return sprite.hitboxScaleY;
	}

	@Kroll.setProperty
	public void setHitboxScaleY(Object value)
	{
		sprite.hitboxScaleY = Values.ratio(value, sprite.hitboxScaleY);
	}

	/** 'rect' (default) or 'circle' — balls and asteroids want circles. */
	@Kroll.getProperty
	public String getHitboxShape()
	{
		return sprite.circleHitbox ? "circle" : sprite.obbHitbox ? "rotatedRect" : "rect";
	}

	@Kroll.setProperty
	public void setHitboxShape(String value)
	{
		sprite.circleHitbox = "circle".equals(value);
		sprite.obbHitbox = "rotatedRect".equals(value);
	}

	/** Swept AABB: this sprite's movement is collision-tested as a path,
	 *  so fast bullets can't tunnel through thin targets or solids. */
	@Kroll.getProperty
	public boolean getSwept()
	{
		return sprite.swept;
	}

	@Kroll.setProperty
	public void setSwept(boolean value)
	{
		sprite.swept = value;
	}

	@Kroll.getProperty
	public boolean getDebug()
	{
		return sprite.debug;
	}

	@Kroll.setProperty
	public void setDebug(boolean value)
	{
		sprite.debug = value;
	}

	@Kroll.getProperty
	public String getCollisionGroup()
	{
		return sprite.collisionGroup;
	}

	@Kroll.setProperty
	public void setCollisionGroup(String value)
	{
		sprite.collisionGroup = value;
	}

	@Kroll.getProperty
	public String[] getCollidesWith()
	{
		Set<String> groups = sprite.collidesWith;
		return (groups != null) ? groups.toArray(new String[0]) : new String[0];
	}

	@Kroll.setProperty
	public void setCollidesWith(Object groups)
	{
		sprite.collidesWith = groupSet(groups);
	}

	/** An array of group names, or a single name as shorthand; null clears. */
	private static Set<String> groupSet(Object groups)
	{
		if (groups == null) {
			return null;
		}
		Set<String> set = new HashSet<>();
		if (groups instanceof Object[]) {
			for (Object g : (Object[]) groups) {
				if (g != null) {
					set.add(TiConvert.toString(g));
				}
			}
		} else {
			set.add(TiConvert.toString(groups));
		}
		return set;
	}

	// --- Solid collision (platformer) -------------------------------------

	@Kroll.getProperty
	public String[] getSolidWith()
	{
		Set<String> groups = sprite.solidWith;
		return (groups != null) ? groups.toArray(new String[0]) : new String[0];
	}

	@Kroll.setProperty
	public void setSolidWith(Object groups)
	{
		sprite.solidWith = groupSet(groups);
	}

	/** True while standing on a solid (read-only; e.g. gate jumping on it). */
	@Kroll.getProperty
	public boolean getOnGround()
	{
		return sprite.onGround;
	}

	/** True while pressed against a solid on the left (read-only — wall jumps). */
	@Kroll.getProperty
	public boolean getOnWallLeft()
	{
		return sprite.wallSide < 0;
	}

	/** True while pressed against a solid on the right (read-only — wall jumps). */
	@Kroll.getProperty
	public boolean getOnWallRight()
	{
		return sprite.wallSide > 0;
	}

	/** As a solid: riders only land on the top edge — they jump up
	 *  through it and are never blocked sideways (pass-through floors). */
	@Kroll.getProperty
	public boolean getOneWay()
	{
		return sprite.oneWay;
	}

	@Kroll.setProperty
	public void setOneWay(boolean value)
	{
		sprite.oneWay = value;
	}

	/** As a solid: 'block' (default, immovable wall), 'contain' (inward
	 *  circular boundary — matched circles are kept inside it) or 'push'
	 *  (a body in its own right: a matched circle and this one share the
	 *  separation and exchange momentum). The last two are circle-on-circle
	 *  only; anything else falls back to 'block'. */
	@Kroll.getProperty
	public String getSolidMode()
	{
		switch (sprite.solidMode) {
			case Sprite.SOLID_CONTAIN:
				return "contain";
			case Sprite.SOLID_PUSH:
				return "push";
			default:
				return "block";
		}
	}

	@Kroll.setProperty
	public void setSolidMode(String value)
	{
		sprite.solidMode = solidModeFromString(value);
	}

	private static int solidModeFromString(String value)
	{
		if ("contain".equals(value)) {
			return Sprite.SOLID_CONTAIN;
		}
		if ("push".equals(value)) {
			return Sprite.SOLID_PUSH;
		}
		return Sprite.SOLID_BLOCK; // unknown values behave like today
	}

	/** Fraction of speed shed per second to the surface (0 = none, the
	 *  default). Rolling friction for ordinary sprites — `drag` only ever
	 *  worked inside carMode. Stopped outright below 4 px/s. */
	@Kroll.getProperty
	public float getLinearDamping()
	{
		return sprite.linearDamping;
	}

	@Kroll.setProperty
	public void setLinearDamping(float value)
	{
		sprite.linearDamping = Math.max(0f, value);
	}

	/** As a solid: whether riders inherit this sprite's movement (moving
	 *  platforms; default true). Set false for world-scroll terrain that
	 *  moves under a player who's meant to stay put (endless runners). */
	@Kroll.getProperty
	public boolean getCarryRiders()
	{
		return sprite.carryRiders;
	}

	@Kroll.setProperty
	public void setCarryRiders(boolean value)
	{
		sprite.carryRiders = value;
	}

	@Kroll.getProperty
	public float getRestitution()
	{
		return sprite.restitution;
	}

	@Kroll.setProperty
	public void setRestitution(Object value)
	{
		sprite.restitution = Values.ratio(value, sprite.restitution);
	}

	/** Weight of a `solidMode: 'push'` body relative to its partner's
	 *  (default 1; only the ratio matters). Non-positive values are
	 *  ignored — a body without weight has no collision response at all. */
	@Kroll.getProperty
	public float getMass()
	{
		return sprite.mass;
	}

	@Kroll.setProperty
	public void setMass(float value)
	{
		if (value > 0f && !Float.isNaN(value) && !Float.isInfinite(value)) {
			sprite.mass = value;
		}
	}

	/** Terminal velocity in px/s: downward speed is capped here after
	 *  gravity and damping; 0 = uncapped (the default). Upward speed is
	 *  never touched. */
	@Kroll.getProperty
	public float getMaxFallSpeed()
	{
		return sprite.maxFallSpeed;
	}

	@Kroll.setProperty
	public void setMaxFallSpeed(float value)
	{
		sprite.maxFallSpeed = Math.max(0f, value);
	}

	/** Max fall speed (px/s) while pressed against a wall; 0 = no wall slide. */
	@Kroll.getProperty
	public float getWallSlideSpeed()
	{
		return sprite.wallSlideSpeed;
	}

	@Kroll.setProperty
	public void setWallSlideSpeed(float value)
	{
		sprite.wallSlideSpeed = Math.max(0f, value);
	}

	/** Minimum compensated normal speed (px/s) for solidimpact. */
	@Kroll.getProperty
	public float getImpactThreshold()
	{
		return sprite.impactThreshold;
	}

	@Kroll.setProperty
	public void setImpactThreshold(Object value)
	{
		sprite.impactThreshold = Math.max(0f, TiConvert.toFloat(value, 40f));
	}

	// --- Idle animation ---------------------------------------------------

	@Kroll.getProperty
	public boolean getIdleAnimation()
	{
		return sprite.idleAnimation;
	}

	@Kroll.setProperty
	public void setIdleAnimation(boolean value)
	{
		sprite.idleAnimation = value;
	}

	@Kroll.getProperty
	public float getIdleRotation()
	{
		return sprite.idleRotation;
	}

	@Kroll.setProperty
	public void setIdleRotation(float value)
	{
		sprite.idleRotation = value;
	}

	@Kroll.getProperty
	public float getIdleMovement()
	{
		return sprite.idleMovement;
	}

	@Kroll.setProperty
	public void setIdleMovement(float value)
	{
		sprite.idleMovement = value;
	}

	@Kroll.getProperty
	public float getIdleSpeed()
	{
		return sprite.idleSpeed;
	}

	@Kroll.setProperty
	public void setIdleSpeed(float value)
	{
		sprite.idleSpeed = value;
	}

	// --- Sheet animation --------------------------------------------------

	/** sprite.play('attack', { then: 'idle' }) chains natively: as each
	 *  non-looping animation finishes, the next queued name plays without
	 *  a round-trip through an animationcomplete handler. `then` accepts
	 *  a name or an array of names; animationcomplete still fires per
	 *  finished animation. */
	@Kroll.method
	public boolean play(String name, @Kroll.argument(optional = true) KrollDict options)
	{
		String[] then = null;
		if (options != null && options.containsKey("then")) {
			Object value = options.get("then");
			if (value instanceof Object[]) {
				Object[] raw = (Object[]) value;
				then = new String[raw.length];
				for (int i = 0; i < raw.length; i++) {
					then[i] = TiConvert.toString(raw[i]);
				}
			} else if (value != null) {
				then = new String[] { TiConvert.toString(value) };
			}
		}
		if (!sprite.play(name, then)) {
			Log.w(LCAT, "Unknown animation: " + name);
			return false;
		}
		return true;
	}

	@Kroll.method
	public void stop()
	{
		sprite.stop();
	}

	@Kroll.getProperty
	public String getAnimation()
	{
		return sprite.currentAnimationName();
	}

	// --- Tweens -----------------------------------------------------------

	/**
	 * Native tween: sprite.animate({ x: 300, rotation: 90, duration: 500,
	 * easing: 'easeOut' }). Fires 'complete' when done. Duration/delay in ms.
	 * Optional 'frame' sets that sheet frame once the tween finishes.
	 */
	@Kroll.method
	public void animate(KrollDict options)
	{
		if (options == null) {
			return;
		}
		Tween tween = new Tween();
		if (options.containsKey("x")) {
			tween.toX = TiConvert.toFloat(options.get("x"), sprite.x);
		}
		if (options.containsKey("y")) {
			tween.toY = TiConvert.toFloat(options.get("y"), sprite.y);
		}
		if (options.containsKey("scale")) {
			float s = Values.ratio(options.get("scale"), sprite.scaleX);
			tween.toScaleX = s;
			tween.toScaleY = s;
		}
		if (options.containsKey("scaleX")) {
			tween.toScaleX = TiConvert.toFloat(options.get("scaleX"), sprite.scaleX);
		}
		if (options.containsKey("scaleY")) {
			tween.toScaleY = TiConvert.toFloat(options.get("scaleY"), sprite.scaleY);
		}
		if (options.containsKey("rotation")) {
			tween.toRotation = TiConvert.toFloat(options.get("rotation"), sprite.rotation);
		}
		if (options.containsKey("opacity")) {
			tween.toOpacity = TiConvert.toFloat(options.get("opacity"), sprite.opacity);
		}
		if (options.containsKey("glowOpacity")) {
			tween.toGlowOpacity = TiConvert.toFloat(options.get("glowOpacity"), sprite.glowOpacity);
		}
		if (options.containsKey("duration")) {
			tween.duration = TiConvert.toFloat(options.get("duration"), 300f) / 1000f;
		}
		if (options.containsKey("delay")) {
			tween.delay = TiConvert.toFloat(options.get("delay"), 0f) / 1000f;
		}
		if (options.containsKey("easing")) {
			tween.easing = TiConvert.toString(options.get("easing"));
		}
		if (options.containsKey("frame")) {
			tween.endFrame = TiConvert.toInt(options.get("frame"), sprite.frame);
		}
		sprite.addTween(tween);
	}

	@Kroll.method
	public void clearTweens()
	{
		sprite.clearTweens();
	}

	// --- Path following ---------------------------------------------------

	/**
	 * sprite.followPath(points, { speed, loop, rotate, smoothing }):
	 * walks the sprite along the points (array of {x, y} objects or
	 * [x, y] pairs) natively at `speed` px/s (default 100). `loop` runs
	 * the path as a closed circuit; `rotate` turns the sprite to face
	 * along the path (0 = up); `smoothing` rounds corners with that
	 * radius in px. Fires 'pathcomplete' when a non-looping run ends.
	 * followPath(null) stops following in place.
	 */
	@Kroll.method
	public void followPath(Object points, @Kroll.argument(optional = true) KrollDict options)
	{
		if (!(points instanceof Object[])) {
			sprite.path = null;
			return;
		}
		Object[] list = (Object[]) points;
		float[] xs = new float[list.length];
		float[] ys = new float[list.length];
		int count = 0;
		for (Object point : list) {
			if (point instanceof Map) {
				Map<?, ?> map = (Map<?, ?>) point;
				xs[count] = TiConvert.toFloat(map.get("x"), 0f);
				ys[count] = TiConvert.toFloat(map.get("y"), 0f);
				count++;
			} else if (point instanceof Object[] && ((Object[]) point).length >= 2) {
				Object[] pair = (Object[]) point;
				xs[count] = TiConvert.toFloat(pair[0], 0f);
				ys[count] = TiConvert.toFloat(pair[1], 0f);
				count++;
			}
		}
		if (count < 2) {
			Log.w(LCAT, "followPath needs at least two points");
			sprite.path = null;
			return;
		}
		float speed = 100f;
		boolean loop = false;
		boolean rotate = false;
		float smoothing = 0f;
		if (options != null) {
			speed = TiConvert.toFloat(options.get("speed"), 100f);
			loop = TiConvert.toBoolean(options.get("loop"), false);
			rotate = TiConvert.toBoolean(options.get("rotate"), false);
			smoothing = TiConvert.toFloat(options.get("smoothing"), 0f);
		}
		sprite.path = Path.build(Arrays.copyOf(xs, count),
			Arrays.copyOf(ys, count), smoothing, loop, rotate, speed);
	}

	// --- Attachment -------------------------------------------------------

	/**
	 * sprite.attachTo(target, { offsetX: 0, offsetY: -40, rotate: false }):
	 * pins this sprite to another sprite natively — every frame, after
	 * physics and solid resolution, its position becomes the target's
	 * final position plus the offset, with no per-frame JS (name tags,
	 * health bars, shadows). `rotate: true` also copies the target's
	 * rotation and swings the offset around it (turrets, hats); by default
	 * the sprite stays upright. While attached, direct x/y writes,
	 * velocity and position tweens are overwritten each frame; an active
	 * drag wins until the finger lifts. Attaching across coordinate
	 * spaces (screenFixed to world or back) converts automatically.
	 * attachTo(null) detaches. The target's opacity multiplies into
	 * attached sprites, so fading the owner (opacity tweens included)
	 * fades its tags too — their own opacity stays untouched. Removing
	 * the target from the scene also removes every sprite attached to it
	 * (recursively); detach() first to keep one alive.
	 */
	// The target parameter is a plain Object, not SpriteProxy: a typed proxy
	// parameter makes the generated JNI binding pass whatever JS sent
	// straight into the SpriteProxy slot, and a non-proxy value (a plain JS
	// object arrives as a HashMap) aborts the whole app on the JNI type
	// check. With Object + instanceof, a wrong target degrades to a warning.
	@Kroll.method
	public void attachTo(Object target, @Kroll.argument(optional = true) KrollDict options)
	{
		if (!(target instanceof SpriteProxy) || target == this) {
			if (target != null) {
				Log.w(LCAT, "attachTo: target is not a sprite; detaching");
			}
			sprite.attachTarget = null;
			sprite.attachOpacity = 1f;
			return;
		}
		float offsetX = 0f;
		float offsetY = 0f;
		boolean rotate = false;
		if (options != null) {
			offsetX = TiConvert.toFloat(options.get("offsetX"), 0f);
			offsetY = TiConvert.toFloat(options.get("offsetY"), 0f);
			rotate = TiConvert.toBoolean(options.get("rotate"), false);
		}
		sprite.attachOffsetX = offsetX;
		sprite.attachOffsetY = offsetY;
		sprite.attachRotate = rotate;
		sprite.attachTarget = ((SpriteProxy) target).getSprite();
	}

	/** Releases the sprite where it is; x/y are writable again. */
	@Kroll.method
	public void detach()
	{
		sprite.attachTarget = null;
		sprite.attachOpacity = 1f;
	}

	@Kroll.getProperty
	public SpriteProxy getAttachedTo()
	{
		Sprite target = sprite.attachTarget;
		return (target != null && target.proxy instanceof SpriteProxy)
			? (SpriteProxy) target.proxy : null;
	}

	// --- Native engine callbacks (GL thread; fireEvent is thread-safe) ----

	@Override
	public void onAnimationComplete(Sprite s, String animationName)
	{
		if (hasListeners("animationcomplete")) {
			KrollDict data = new KrollDict();
			data.put("animation", animationName);
			fireEvent("animationcomplete", data);
		}
	}

	@Override
	public void onPathComplete(Sprite s)
	{
		if (hasListeners("pathcomplete")) {
			KrollDict data = new KrollDict();
			data.put("x", s.x);
			data.put("y", s.y);
			fireEvent("pathcomplete", data);
		}
	}

	@Override
	public void onTweenComplete(Sprite s)
	{
		if (hasListeners("complete")) {
			KrollDict data = new KrollDict();
			data.put("x", s.x);
			data.put("y", s.y);
			data.put("rotation", s.rotation);
			data.put("scaleX", s.scaleX);
			data.put("scaleY", s.scaleY);
			data.put("opacity", s.opacity);
			fireEvent("complete", data);
		}
	}

	@Override
	public void onCollision(Sprite s, Sprite other)
	{
		if (hasListeners("collision")) {
			KrollDict data = new KrollDict();
			data.put("group", other.collisionGroup);
			data.put("other", other.proxy);
			data.put("x", s.x);
			data.put("y", s.y);
			fireEvent("collision", data);
		}
	}

	@Override
	public void onCollisionEnd(Sprite s, Sprite other)
	{
		if (hasListeners("collisionend")) {
			KrollDict data = new KrollDict();
			data.put("group", other.collisionGroup);
			data.put("other", other.proxy);
			data.put("x", s.x);
			data.put("y", s.y);
			fireEvent("collisionend", data);
		}
	}

	@Override
	public void onLand(Sprite s, Sprite solid)
	{
		if (hasListeners("land")) {
			KrollDict data = new KrollDict();
			data.put("x", s.x);
			data.put("y", s.y);
			if (solid != null) {
				data.put("other", solid.proxy);
				data.put("group", solid.collisionGroup);
			}
			fireEvent("land", data);
		}
	}

	@Override
	public void onWallHit(Sprite s, Sprite solid, int side)
	{
		if (hasListeners("wallhit")) {
			KrollDict data = new KrollDict();
			data.put("side", side < 0 ? "left" : "right");
			data.put("x", s.x);
			data.put("y", s.y);
			if (solid != null) {
				data.put("other", solid.proxy);
				data.put("group", solid.collisionGroup);
			}
			fireEvent("wallhit", data);
		}
	}

	@Override
	public void onSolidImpact(Sprite s, Sprite other, float contactX, float contactY,
			float normalX, float normalY, float speed, float restitution)
	{
		if (hasListeners("solidimpact")) {
			KrollDict data = new KrollDict();
			data.put("group", other.collisionGroup);
			data.put("other", other.proxy);
			data.put("x", s.x);
			data.put("y", s.y);
			data.put("contactX", contactX);
			data.put("contactY", contactY);
			data.put("normalX", normalX);
			data.put("normalY", normalY);
			data.put("speed", speed);
			data.put("restitution", restitution);
			fireEvent("solidimpact", data);
		}
	}

	@Override
	public String getApiName()
	{
		return "ti.game.Sprite";
	}
}
