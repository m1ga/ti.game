package ti.game.engine;

import android.opengl.GLES20;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.nio.ShortBuffer;

/**
 * ES 2.0 sprite batcher: accumulates quads and issues one draw call per
 * texture change (or when full). Vertices are (x, y, u, v, r, g, b, a) with
 * the color premultiplied; bitmaps uploaded via GLUtils are premultiplied,
 * so blending is (ONE, ONE_MINUS_SRC_ALPHA) and the fragment color is
 * texture * vertexColor. Untextured shapes (debug overlays) draw with the
 * TextureManager's 1x1 white texture. GL thread only.
 */
public class SpriteBatch
{
	// Blend modes, all on premultiplied colors. Sprites/emitters carry one
	// of these; the batcher flushes once per mode change.
	public static final int BLEND_NORMAL = 0;   // (ONE, ONE_MINUS_SRC_ALPHA)
	public static final int BLEND_ADD = 1;      // (ONE, ONE) — brighten
	public static final int BLEND_MULTIPLY = 2; // (DST_COLOR, ONE_MINUS_SRC_ALPHA) — darken
	public static final int BLEND_SCREEN = 3;   // (ONE, ONE_MINUS_SRC_COLOR) — soft lighten

	public static final int BLEND_LIGHT = 4;
	public static final int BLEND_LIT = 5;
	public static final int BLEND_LIT_COVER = 6;
	public static final int BLEND_LIGHT_ACCENT = 7;
	public static final int BLEND_LIT_BASE = 8;
	public static final int BLEND_LIT_BODY = 9;
	boolean maskPass;

	private static final int MAX_QUADS = 1000;
	private static final int FLOATS_PER_VERTEX = 8; // x, y, u, v, r, g, b, a
	private static final int VERTICES_PER_QUAD = 4;
	private static final int INDICES_PER_QUAD = 6;

	private static final String VERTEX_SHADER =
		"uniform mat4 uProj;\n"
		+ "attribute vec2 aPos;\n"
		+ "attribute vec2 aUV;\n"
		+ "attribute vec4 aColor;\n"
		+ "varying vec2 vUV;\n"
		+ "varying vec4 vColor;\n"
		+ "varying mediump vec2 vLocal;\n"
		+ "void main() {\n"
		+ "  gl_Position = uProj * vec4(aPos, 0.0, 1.0);\n"
		+ "  vUV = aUV;\n"
		+ "  vLocal = vec2(step(1.5, abs(aColor.a)), step(0.0, aColor.a));\n"
		+ "  vColor = vec4(aColor.rgb, abs(aColor.a) - 2.0 * vLocal.x);\n"
		+ "}\n";

	private static final String FRAGMENT_SHADER =
		"precision mediump float;\n"
		+ "uniform sampler2D uTex;\n"
		+ "varying vec2 vUV;\n"
		+ "varying vec4 vColor;\n"
		+ "void main() {\n"
		+ "  gl_FragColor = texture2D(uTex, vUV) * vColor;\n"
		+ "}\n";

	// Silhouette shader: the frame's alpha tinted with the vertex color,
	// ignoring the art's own colors — flashes, glow masks (built from it
	// and composited with it) and the offscreen silhouette pass.
	private static final String GLOW_FRAGMENT_SHADER =
		"precision mediump float;\n"
		+ "uniform sampler2D uTex;\n"
		+ "varying vec2 vUV;\n"
		+ "varying vec4 vColor;\n"
		+ "void main() {\n"
		+ "  gl_FragColor = vColor * texture2D(uTex, vUV).a;\n"
		+ "}\n";

	// Attribute locations are bound identically for both programs so
	// flush() never cares which one is active.
	private static final int ATTR_POS = 0;
	private static final int ATTR_UV = 1;
	private static final int ATTR_COLOR = 2;

	// Glow halos: blurred silhouette masks, built offscreen between
	// frames and cached — one textured quad per glow at draw time.
	private final GlowMaskCache glowMasks = new GlowMaskCache();

	private final float[] vertices = new float[MAX_QUADS * VERTICES_PER_QUAD * FLOATS_PER_VERTEX];
	private final FloatBuffer buffer;
	private final ShortBuffer indices;
	private int quadCount = 0;
	private int currentTexture = -1;
	private int blendMode = BLEND_NORMAL;

	// The mask holds the union of the lights' coverage in alpha. Restore
	// untinted RGB under it, leaving the receiver's opacity unchanged.
	private static final String LIGHT_SHADER =
		"precision mediump float;\n"
		+ "uniform sampler2D uTex, uMask;\n"
		+ "uniform vec2 uInverseSize;\n"
		+ "uniform int uLightMode;\n"
		+ "varying vec2 vUV; varying vec4 vColor; varying mediump vec2 vLocal;\n"
		+ "void main() {\n"
		+ "  vec4 c = texture2D(uTex, vUV);\n"
		+ "  if (uLightMode == 1) { gl_FragColor = c * vColor * (0.12 + 0.88 * c.a * c.a); return; }\n"
		+ "  const float coverageScale = 2.8;\n"
		+ "  vec4 mask = texture2D(uMask, gl_FragCoord.xy * uInverseSize);\n"
		+ "  float a = mask.a;\n"
		+ "  if (uLightMode >= 2) {\n"
		+ "    float gain = 2.2 / (1.0 + 1.2 * min(1.0, coverageScale * a));\n"
		+ "    float weight = smoothstep(0.66, 0.83, vLocal.y);\n"
		+ "    if (uLightMode == 3) {\n"
		+ "      float edge = smoothstep(0.12, 0.43, abs(vLocal.x - 0.5));\n"
		+ "      float top = 1.0 - smoothstep(0.12, 0.41, vLocal.y);\n"
		+ "      weight = mix(0.18 + 0.68 * edge + 0.35 * top * (1.0 - edge), 1.0, weight);\n"
		+ "    }\n"
		+ "    a = mask.r + max(0.0, a - mask.r) * gain * weight;\n"
		+ "  }\n"
		+ "  gl_FragColor = c * mix(vColor, vec4(vColor.a), min(1.0, coverageScale * a));\n"
		+ "}\n";
	private int lightProgram, lightTexture, lightProjection, lightMode, lightSize;

	void setLightMask(int texture, int width, int height)
	{
		lightTexture = texture;
		if (texture == 0) return;
		if (lightProgram == 0) {
			lightProgram = buildProgram(LIGHT_SHADER);
			lightProjection = GLES20.glGetUniformLocation(lightProgram, "uProj");
			lightMode = GLES20.glGetUniformLocation(lightProgram, "uLightMode");
			lightSize = GLES20.glGetUniformLocation(lightProgram, "uInverseSize");
			GLES20.glUseProgram(lightProgram);
			GLES20.glUniform1i(GLES20.glGetUniformLocation(lightProgram, "uTex"), 0);
			GLES20.glUniform1i(GLES20.glGetUniformLocation(lightProgram, "uMask"), 1);
		}
		GLES20.glActiveTexture(GLES20.GL_TEXTURE1);
		GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture);
		GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
		GLES20.glUseProgram(lightProgram);
		GLES20.glUniform2f(lightSize, 1f / width, 1f / height);
	}

	private int program = 0;
	private int glowProgram = 0;
	private int activeProgram = 0;
	private int uProj, uTex;             // main program
	private int uProjGlow, uTexGlow;     // glow program
	private float[] projection;          // world space (camera + zoom + shake)
	private float[] screenProjection;    // surface pixels (screenFixed sprites)
	private boolean screenSpace = false;
	private float pixelOriginX;
	private float pixelOriginY;
	private float pixelScale = 1f;
	// Camera travel + shake this frame — parallax sprites (scrollFactor
	// != 1) draw offset by the unapplied share of it, which equals
	// scaling the camera translation by scrollFactor without touching
	// the projection (no batch flush per parallax layer).
	private float cameraTravelX;
	private float cameraTravelY;
	private boolean worldWrapXEnabled;
	private float worldWrapMinX;
	private float worldWrapMaxX;
	private float worldWrapReferenceX;

	// Per-frame diagnostics, reset by begin(). Plain int increments: a
	// branch to skip them would cost more than the increment does.
	// Read them right after the scene's end(), not at the end of the
	// frame — the screen-space pass calls begin() again and resets them.
	public int drawCalls = 0;
	public int textureSwitches = 0;

	public SpriteBatch()
	{
		buffer = ByteBuffer.allocateDirect(vertices.length * 4)
			.order(ByteOrder.nativeOrder())
			.asFloatBuffer();
		// Both triangles share the diagonal. Client memory survives context
		// loss, and the same winding and UVs work for every batch and pass.
		indices = ByteBuffer.allocateDirect(MAX_QUADS * INDICES_PER_QUAD * 2)
			.order(ByteOrder.nativeOrder())
			.asShortBuffer();
		for (int i = 0; i < MAX_QUADS * VERTICES_PER_QUAD; i += VERTICES_PER_QUAD) {
			indices.put((short) i).put((short) (i + 1)).put((short) (i + 2));
			indices.put((short) (i + 1)).put((short) (i + 3)).put((short) (i + 2));
		}
		indices.flip();
	}

	/** (Re)creates shaders; call from onSurfaceCreated. */
	public void createGLResources()
	{
		lightProgram = lightTexture = 0;
		program = buildProgram(FRAGMENT_SHADER);
		uProj = GLES20.glGetUniformLocation(program, "uProj");
		uTex = GLES20.glGetUniformLocation(program, "uTex");
		glowProgram = buildProgram(GLOW_FRAGMENT_SHADER);
		uProjGlow = GLES20.glGetUniformLocation(glowProgram, "uProj");
		uTexGlow = GLES20.glGetUniformLocation(glowProgram, "uTex");
		glowMasks.createGLResources();
	}

	/** Builds the glow masks requested last frame and frees idle ones;
	 *  call once per frame before the first begin (it renders offscreen). */
	public void buildGlowMasks()
	{
		glowMasks.beginFrame(this);
	}

	/**
	 * Offscreen silhouette pass for GlowMaskCache: the silhouette's quad(s)
	 * in sprite-local units (origin at the sprite's top-left, unscaled,
	 * unrotated) through the silhouette shader in solid white, with the
	 * cache's projection. Call between frames only — it runs its own
	 * begin/end and leaves the batch idle.
	 */
	void renderSilhouette(GlowMaskCache.Silhouette key, float[] ortho)
	{
		SpriteSheet sheet = key.sheet;
		int texture = sheet.textureId();
		begin(ortho, ortho, 0f, 0f, 1f, 0f, 0f);
		useProgram(glowProgram);
		if (key.layout instanceof TextSprite.Layout) {
			putGlyphQuads(sheet, (TextSprite.Layout) key.layout, texture, 0f, 0f, 0f, 0f,
				1f, 0f, 1f, 1f, 1f, 1f, 1f, 1f);
		} else {
			ensureCapacity(texture);
			putQuad(0f, 0f, key.u0, key.v0,
				key.w, 0f, key.u1, key.v0,
				0f, key.h, key.u0, key.v1,
				key.w, key.h, key.u1, key.v1,
				1f, 1f, 1f, 1f);
		}
		end();
	}

	private static int buildProgram(String fragmentSource)
	{
		int vs = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER);
		int fs = compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentSource);
		int p = GLES20.glCreateProgram();
		GLES20.glAttachShader(p, vs);
		GLES20.glAttachShader(p, fs);
		GLES20.glBindAttribLocation(p, ATTR_POS, "aPos");
		GLES20.glBindAttribLocation(p, ATTR_UV, "aUV");
		GLES20.glBindAttribLocation(p, ATTR_COLOR, "aColor");
		GLES20.glLinkProgram(p);
		GLES20.glDeleteShader(vs);
		GLES20.glDeleteShader(fs);
		return p;
	}

	private static int compileShader(int type, String source)
	{
		int shader = GLES20.glCreateShader(type);
		GLES20.glShaderSource(shader, source);
		GLES20.glCompileShader(shader);
		return shader;
	}

	public void begin(float[] projectionMatrix, float[] screenProjectionMatrix,
					  float originX, float originY, float screenScale,
					  float travelX, float travelY)
	{
		projection = projectionMatrix;
		screenProjection = screenProjectionMatrix;
		screenSpace = false;
		pixelOriginX = originX;
		pixelOriginY = originY;
		pixelScale = Math.max(0.0001f, screenScale);
		setCameraTravel(travelX, travelY);
		quadCount = 0;
		currentTexture = -1;
		activeProgram = 0;
		blendMode = BLEND_NORMAL;
		drawCalls = 0;
		textureSwitches = 0;
		useProgram(program);
		GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
		GLES20.glEnable(GLES20.GL_BLEND);
		GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA);
	}

	void setCameraTravel(float x, float y)
	{
		cameraTravelX = x;
		cameraTravelY = y;
	}

	/** Circular draw configuration for this frame. */
	public void setWorldWrapX(boolean enabled, float minX, float maxX, float referenceX)
	{
		worldWrapXEnabled = enabled && maxX > minX;
		worldWrapMinX = minX;
		worldWrapMaxX = maxX;
		worldWrapReferenceX = referenceX;
	}

	public boolean worldWrapXEnabled()
	{
		return worldWrapXEnabled;
	}

	public float worldWrapMinX()
	{
		return worldWrapMinX;
	}

	public float worldWrapWidth()
	{
		return worldWrapXEnabled ? worldWrapMaxX - worldWrapMinX : 0f;
	}

	private float nearestWorldX(float x)
	{
		float width = worldWrapWidth();
		return width > 0f
			? x + (float) Math.floor((worldWrapReferenceX - x) / width + 0.5f) * width : x;
	}

	/**
	 * Switches the glBlendFunc for one of the BLEND_* modes (all assume
	 * premultiplied colors): add brightens the backdrop (glows, fire,
	 * lasers), multiply darkens it (shadows, stains), screen lightens it
	 * softly without blowing out to white (fog, soft light). Flushes the
	 * pending batch on change, so mode switches cost one draw call.
	 */
	public void setBlendMode(int mode)
	{
		if (mode == BLEND_LIGHT_ACCENT && !maskPass) mode = BLEND_LIGHT;
		if (mode == BLEND_LIT_COVER && !maskPass) mode = BLEND_LIT;
		if (mode == blendMode) {
			return;
		}
		flush();
		switch (mode) {
			case BLEND_LIGHT_ACCENT:
				// Only alpha collects secondary light. RGB stores primary coverage.
				GLES20.glBlendFuncSeparate(GLES20.GL_ZERO, GLES20.GL_ONE, GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA);
				break;
			case BLEND_LIT_COVER:
				// Opaque roofs erase earlier light. Higher sources draw afterwards.
				GLES20.glBlendFunc(GLES20.GL_ZERO, GLES20.GL_ONE_MINUS_SRC_ALPHA);
				break;
			case BLEND_ADD:
				GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE);
				break;
			case BLEND_MULTIPLY:
				// dst * (src + 1 - srcA): multiplies where the sprite is
				// opaque, leaves the backdrop alone where it's transparent
				GLES20.glBlendFunc(GLES20.GL_DST_COLOR, GLES20.GL_ONE_MINUS_SRC_ALPHA);
				break;
			case BLEND_SCREEN:
				// src + dst * (1 - src): inverse-multiply, converges on
				// white instead of overshooting like add does
				GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_COLOR);
				break;
			default:
				GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA);
				break;
		}
		blendMode = mode;
	}

	/** JS-facing name → BLEND_* constant; unknown strings = normal. */
	public static int blendModeFromString(String value)
	{
		if ("lightAccent".equals(value)) return BLEND_LIGHT_ACCENT;
		if ("litBody".equals(value)) return BLEND_LIT_BODY;
		if ("litBase".equals(value)) return BLEND_LIT_BASE;
		if ("light".equals(value)) return BLEND_LIGHT;
		if ("litCover".equals(value)) return BLEND_LIT_COVER;
		if ("lit".equals(value)) return BLEND_LIT;
		if ("add".equals(value)) {
			return BLEND_ADD;
		}
		if ("multiply".equals(value)) {
			return BLEND_MULTIPLY;
		}
		if ("screen".equals(value)) {
			return BLEND_SCREEN;
		}
		return BLEND_NORMAL;
	}

	/** BLEND_* constant → JS-facing name. */
	public static String blendModeName(int mode)
	{
		switch (mode) {
			case BLEND_LIGHT_ACCENT: return "lightAccent";
			case BLEND_LIT_BODY: return "litBody";
			case BLEND_LIT_BASE: return "litBase";
			case BLEND_LIGHT: return "light";
			case BLEND_LIT_COVER: return "litCover";
			case BLEND_LIT: return "lit";
			case BLEND_ADD:
				return "add";
			case BLEND_MULTIPLY:
				return "multiply";
			case BLEND_SCREEN:
				return "screen";
			default:
				return "normal";
		}
	}

	/**
	 * Screen space = the identity projection in surface pixels: screenFixed
	 * sprites (HUDs) ignore camera position, zoom and shake. Flushes the
	 * pending batch on change, like a texture or blend switch.
	 */
	public void setScreenSpace(boolean fixed)
	{
		if (fixed == screenSpace) {
			return;
		}
		flush();
		screenSpace = fixed;
		uploadProjection(activeProgram);
	}

	private void uploadProjection(int p)
	{
		GLES20.glUniformMatrix4fv((p == program) ? uProj : uProjGlow, 1, false,
			screenSpace ? screenProjection : projection, 0);
	}

	/** Flush and switch programs; both share attribute locations. */
	private void useProgram(int p)
	{
		if (p == activeProgram) {
			return;
		}
		flush();
		GLES20.glUseProgram(p);
		uploadProjection(p);
		GLES20.glUniform1i((p == program) ? uTex : uTexGlow, 0);
		activeProgram = p;
	}

	private void ensureCapacity(int texture)
	{
		if (texture != currentTexture) {
			flush();
			currentTexture = texture;
			textureSwitches++;
		}
		if (quadCount >= MAX_QUADS) {
			flush();
		}
	}

	public void draw(Sprite s)
	{
		draw(s, parallaxX(s), parallaxY(s), s.drawWidth(), s.drawHeight(), s.effectiveOpacity());
	}

	void draw(Sprite s, float x, float y, float w, float h, float opacity)
	{
		if (s instanceof TextSprite) {
			drawText((TextSprite) s, x, y, opacity);
			return;
		}
		SpriteSheet sheet = s.sheet;
		if (sheet == null || !sheet.isReady()) {
			return;
		}
		SpriteSheet.Frame f = sheet.frame(s.frame);
		if (f == null) {
			return;
		}
		setScreenSpace(s.screenFixed);
		setBlendMode(s.blendMode);
		ensureCapacity(sheet.textureId());

		float ax = s.anchorX * w;
		float ay = s.anchorY * h;
		double rad = Math.toRadians(s.rotation);
		float cos = (float) Math.cos(rad);
		float sin = (float) Math.sin(rad);
		float sx = s.scaleX;
		float sy = s.scaleY;
		float alpha = Math.max(0f, Math.min(1f, opacity));
		if (s.pixelSnap) {
			x = snapToPixel(s, x, pixelOriginX);
			y = snapToPixel(s, y, pixelOriginY);
		}

		// tileRepeat: run the UVs past 1 so GL_REPEAT tiles the texture at
		// its native pixel size instead of stretching it across the sprite
		float u0 = f.u0;
		float v0 = f.v0;
		float u1 = f.u1;
		float v1 = f.v1;
		if (s.tileRepeatX && f.width > 0f) {
			u1 = f.u0 + (f.u1 - f.u0) * (w / f.width);
		}
		if (s.tileRepeatY && f.height > 0f) {
			v1 = f.v0 + (f.v1 - f.v0) * (h / f.height);
		}
		// The glow mask is keyed on the unflipped rect; flips mirror it
		float ku0 = u0, kv0 = v0, ku1 = u1, kv1 = v1;

		// flip: mirror the texture by swapping the UV range end-for-end
		if (s.flipX) {
			float t = u0;
			u0 = u1;
			u1 = t;
		}
		if (s.flipY) {
			float t = v0;
			v0 = v1;
			v1 = t;
		}

		// Corners in local space relative to the anchor, scaled then rotated
		float lx0 = -ax * sx, ly0 = -ay * sy;             // top-left
		float lx1 = (w - ax) * sx, ly1 = -ay * sy;        // top-right
		float lx2 = -ax * sx, ly2 = (h - ay) * sy;        // bottom-left
		float lx3 = (w - ax) * sx, ly3 = (h - ay) * sy;   // bottom-right

		float x0 = x + lx0 * cos - ly0 * sin, y0 = y + lx0 * sin + ly0 * cos;
		float x1 = x + lx1 * cos - ly1 * sin, y1 = y + lx1 * sin + ly1 * cos;
		float x2 = x + lx2 * cos - ly2 * sin, y2 = y + lx2 * sin + ly2 * cos;
		float x3 = x + lx3 * cos - ly3 * sin, y3 = y + lx3 * sin + ly3 * cos;

		// Glow: the cached blurred mask, one quad padded past the sprite
		// rect, through the same anchor/scale/rotation as the frame
		float blur = s.glowBlur;
		float glow = Math.max(0f, Math.min(1f, s.glowOpacity)) * alpha;
		if (blur > 0f && glow > 0f) {
			GlowMaskCache.Entry mask = glowMasks.lookup(sheet, null, ku0, kv0, ku1, kv1, w, h,
				GlowMaskCache.localSigma(blur, sx), GlowMaskCache.localSigma(blur, sy));
			if (mask != null) {
				putGlowMask(mask, x, y, ax, ay, w, h, cos, sin, sx, sy, s.flipX, s.flipY,
					s.glowR * glow, s.glowG * glow, s.glowB * glow, glow);
				ensureCapacity(sheet.textureId());
			}
		}

		putQuad(x0, y0, u0, v0,
			x1, y1, u1, v0,
			x2, y2, u0, v1,
			x3, y3, u1, v1,
			s.tintR * alpha, s.tintG * alpha, s.tintB * alpha, alpha);

		// Flash: the silhouette shader stamps a solid-color copy of the
		// frame on top, fading out as flashRemaining runs down — reads as
		// the whole sprite lighting up (damage), which a multiplicative
		// tint can't do (white tint = no change).
		float flashLeft = s.flashRemaining;
		float flashDuration = s.flashDuration;
		if (flashLeft > 0f && flashDuration > 0f) {
			float fa = Math.min(1f, flashLeft / flashDuration) * alpha;
			useProgram(glowProgram);
			ensureCapacity(sheet.textureId());
			putQuad(x0, y0, u0, v0,
				x1, y1, u1, v0,
				x2, y2, u0, v1,
				x3, y3, u1, v1,
				s.flashR * fa, s.flashG * fa, s.flashB * fa, fa);
			useProgram(program);
		}
	}

	/** The glow mask quad: sprite-local rect [-padX, w+padX] x [-padY,
	 *  h+padY] through the sprite transform, mask UVs mirrored for flips.
	 *  Switches to the silhouette program and back (two draw calls). */
	private void putGlowMask(GlowMaskCache.Entry mask, float x, float y, float ax, float ay,
							 float w, float h, float cos, float sin, float sx, float sy,
							 boolean flipX, boolean flipY, float r, float g, float b, float a)
	{
		float lx0 = (-mask.padX - ax) * sx, ly0 = (-mask.padY - ay) * sy;
		float lx1 = (w + mask.padX - ax) * sx, ly1 = ly0;
		float lx2 = lx0, ly2 = (h + mask.padY - ay) * sy;
		float lx3 = lx1, ly3 = ly2;
		float u0 = flipX ? 1f : 0f, u1 = 1f - u0;
		float v0 = flipY ? 1f : 0f, v1 = 1f - v0;
		useProgram(glowProgram);
		ensureCapacity(mask.texture);
		putQuad(x + lx0 * cos - ly0 * sin, y + lx0 * sin + ly0 * cos, u0, v0,
			x + lx1 * cos - ly1 * sin, y + lx1 * sin + ly1 * cos, u1, v0,
			x + lx2 * cos - ly2 * sin, y + lx2 * sin + ly2 * cos, u0, v1,
			x + lx3 * cos - ly3 * sin, y + lx3 * sin + ly3 * cos, u1, v1,
			r, g, b, a);
		useProgram(program);
	}

	/** Draw-time x for parallax: the sprite keeps (1 - scrollFactor) of the
	 *  camera travel, i.e. only scrollFactor of it moves the sprite. */
	public float parallaxX(Sprite s)
	{
		float x = (!s.screenFixed && s.scrollFactor != 1f)
			? s.x + (1f - s.scrollFactor) * cameraTravelX : s.x;
		return (worldWrapXEnabled && s.wrapWorldX && !s.screenFixed)
			? nearestWorldX(x) : x;
	}

	public float parallaxY(Sprite s)
	{
		return (!s.screenFixed && s.scrollFactor != 1f)
			? s.y + (1f - s.scrollFactor) * cameraTravelY : s.y;
	}

	/** The same draw-time shift for a world-space layer (tile maps) with
	 *  the given scrollFactor; 0 for an ordinary layer. */
	public float parallaxOffsetX(float scrollFactor)
	{
		return (scrollFactor != 1f) ? (1f - scrollFactor) * cameraTravelX : 0f;
	}

	public float parallaxOffsetY(float scrollFactor)
	{
		return (scrollFactor != 1f) ? (1f - scrollFactor) * cameraTravelY : 0f;
	}

	private float snapToPixel(Sprite s, float value, float origin)
	{
		if (s.screenFixed) {
			return (float) Math.floor(value + 0.5f); // already surface pixels
		}
		float screenCoordinate = (value - origin) * pixelScale;
		return origin + (float) Math.floor(screenCoordinate + 0.5f) / pixelScale;
	}

	/**
	 * Text: one quad per glyph, transformed by the sprite's anchor, scale
	 * and rotation like a single frame would be. All glyphs share the
	 * font's texture, so a label is one batch run; the glow mask covers
	 * the whole layout and the flash reuses the silhouette shader per glyph.
	 */
	private void drawText(TextSprite s, float x, float y, float opacity)
	{
		BitmapFont font = s.font;
		if (font == null) {
			return;
		}
		SpriteSheet sheet = font.sheet;
		if (sheet == null || !sheet.isReady()) {
			return;
		}
		TextSprite.Layout layout = s.layout();
		if (layout.count == 0) {
			return;
		}
		setScreenSpace(s.screenFixed);
		setBlendMode(s.blendMode);
		int texture = sheet.textureId();

		float ax = s.anchorX * layout.width;
		float ay = s.anchorY * layout.height;
		double rad = Math.toRadians(s.rotation);
		float cos = (float) Math.cos(rad);
		float sin = (float) Math.sin(rad);
		float sx = s.scaleX;
		float sy = s.scaleY;
		float alpha = Math.max(0f, Math.min(1f, opacity));
		if (s.pixelSnap) {
			x = snapToPixel(s, x, pixelOriginX);
			y = snapToPixel(s, y, pixelOriginY);
		}

		float blur = s.glowBlur;
		float glow = Math.max(0f, Math.min(1f, s.glowOpacity)) * alpha;
		if (blur > 0f && glow > 0f) {
			GlowMaskCache.Entry mask = glowMasks.lookup(sheet, layout, 0f, 0f, 0f, 0f,
				layout.width, layout.height,
				GlowMaskCache.localSigma(blur, sx), GlowMaskCache.localSigma(blur, sy));
			if (mask != null) {
				putGlowMask(mask, x, y, ax, ay, layout.width, layout.height, cos, sin, sx, sy,
					false, false, s.glowR * glow, s.glowG * glow, s.glowB * glow, glow);
			}
		}

		putGlyphQuads(sheet, layout, texture, x, y, ax, ay, cos, sin, sx, sy,
			s.tintR * alpha, s.tintG * alpha, s.tintB * alpha, alpha);

		float flashLeft = s.flashRemaining;
		float flashDuration = s.flashDuration;
		if (flashLeft > 0f && flashDuration > 0f) {
			float fa = Math.min(1f, flashLeft / flashDuration) * alpha;
			useProgram(glowProgram);
			putGlyphQuads(sheet, layout, texture, x, y, ax, ay, cos, sin, sx, sy,
				s.flashR * fa, s.flashG * fa, s.flashB * fa, fa);
			useProgram(program);
		}
	}

	private void putGlyphQuads(SpriteSheet sheet, TextSprite.Layout layout,
							   int texture, float x, float y, float ax, float ay,
							   float cos, float sin, float sx, float sy,
							   float r, float g, float b, float a)
	{
		for (int i = 0; i < layout.count; i++) {
			SpriteSheet.Frame f = sheet.frame(layout.frameIndices[i]);
			if (f == null) {
				continue;
			}
			float qx = layout.quads[i * 4];
			float qy = layout.quads[i * 4 + 1];
			float qw = layout.quads[i * 4 + 2];
			float qh = layout.quads[i * 4 + 3];

			// Quarter-texel UV inset: glyph cells sit edge-to-edge in the
			// atlas, and sampling exactly on a cell boundary can round into
			// the neighboring glyph (an underscore's bar showing up as a
			// 1px line over the char below it). The inset keeps every
			// sample inside the cell without shifting any interior texel.
			float insetU = (f.width > 0f) ? (f.u1 - f.u0) / f.width * 0.25f : 0f;
			float insetV = (f.height > 0f) ? (f.v1 - f.v0) / f.height * 0.25f : 0f;
			float u0 = f.u0 + insetU;
			float u1 = f.u1 - insetU;
			float v0 = f.v0 + insetV;
			float v1 = f.v1 - insetV;

			float lx0 = (qx - ax) * sx, ly0 = (qy - ay) * sy;             // top-left
			float lx1 = (qx + qw - ax) * sx, ly1 = ly0;                   // top-right
			float lx2 = lx0, ly2 = (qy + qh - ay) * sy;                   // bottom-left
			float lx3 = lx1, ly3 = ly2;                                   // bottom-right

			ensureCapacity(texture);
			putQuad(x + lx0 * cos - ly0 * sin, y + lx0 * sin + ly0 * cos, u0, v0,
				x + lx1 * cos - ly1 * sin, y + lx1 * sin + ly1 * cos, u1, v0,
				x + lx2 * cos - ly2 * sin, y + lx2 * sin + ly2 * cos, u0, v1,
				x + lx3 * cos - ly3 * sin, y + lx3 * sin + ly3 * cos, u1, v1,
				r, g, b, a);
		}
	}

	/**
	 * Axis-aligned textured quad with a straight-alpha tint color —
	 * the particle path (premultiplied internally, like drawLine).
	 */
	public void drawFrame(int texture, SpriteSheet.Frame f, float cx, float cy,
						  float halfW, float halfH, float r, float g, float b, float a)
	{
		ensureCapacity(texture);
		putQuad(cx - halfW, cy - halfH, f.u0, f.v0,
			cx + halfW, cy - halfH, f.u1, f.v0,
			cx - halfW, cy + halfH, f.u0, f.v1,
			cx + halfW, cy + halfH, f.u1, f.v1,
			r * a, g * a, b * a, a);
	}

	/**
	 * Textured quad oriented along a segment (rope links): u runs across
	 * the width, v along the segment. Straight-alpha, premultiplied here.
	 */
	public void drawSegment(int texture, SpriteSheet.Frame f, float x0, float y0,
							float x1, float y1, float halfWidth, float alpha)
	{
		setBlendMode(BLEND_NORMAL); // ropes always alpha-blend
		float dx = x1 - x0;
		float dy = y1 - y0;
		float len = (float) Math.sqrt(dx * dx + dy * dy);
		if (len < 1e-6f) {
			return;
		}
		float nx = -dy / len * halfWidth;
		float ny = dx / len * halfWidth;
		ensureCapacity(texture);
		putQuad(x0 - nx, y0 - ny, f.u0, f.v0,
			x0 + nx, y0 + ny, f.u1, f.v0,
			x1 - nx, y1 - ny, f.u0, f.v1,
			x1 + nx, y1 + ny, f.u1, f.v1,
			alpha, alpha, alpha, alpha);
	}

	/**
	 * Debug/shape helper: a solid line segment of the given half-thickness,
	 * drawn with `texture` (normally the white texture). Color is
	 * straight-alpha; premultiplied internally.
	 */
	public void drawLine(int texture, float x0, float y0, float x1, float y1,
						 float halfThickness, float r, float g, float b, float a)
	{
		setBlendMode(BLEND_NORMAL); // debug overlays and skid marks always alpha-blend
		float dx = x1 - x0;
		float dy = y1 - y0;
		float len = (float) Math.sqrt(dx * dx + dy * dy);
		if (len < 1e-6f) {
			dx = 1f;
			dy = 0f;
			len = 1f;
		}
		float nx = -dy / len * halfThickness;
		float ny = dx / len * halfThickness;

		ensureCapacity(texture);
		putQuad(x0 + nx, y0 + ny, 0.5f, 0.5f,
			x1 + nx, y1 + ny, 0.5f, 0.5f,
			x0 - nx, y0 - ny, 0.5f, 0.5f,
			x1 - nx, y1 - ny, 0.5f, 0.5f,
			r * a, g * a, b * a, a);
	}

	/** Corners: top-left, top-right, bottom-left, bottom-right. */
	private void putQuad(float x0, float y0, float u0, float v0,
						 float x1, float y1, float u1, float v1,
						 float x2, float y2, float u2, float v2,
						 float x3, float y3, float u3, float v3,
						 float r, float g, float b, float a)
	{
		// The light mask stores coverage, not color: tints, flashes and
		// glows must not leak into its RGB channels.
		if (maskPass) {
			r = g = b = a;
		}
		// A negative vertex alpha marks the top of the artwork. The vertex
		// shader restores opacity before interpolation. No extra buffer or
		// per-frame uniforms, including for mirrored frames in an atlas.
		boolean body = blendMode == BLEND_LIT_BODY;
		float top = (body || blendMode == BLEND_LIT_BASE) && v0 < v2 ? -a : a;
		float bottom = (body || blendMode == BLEND_LIT_BASE) && v0 > v2 ? -a : a;
		// Pack the horizontal coordinate outside the [0,1] opacity range.
		float rightTop = body ? (top < 0 ? top - 2 : top + 2) : top;
		float rightBottom = body ? (bottom < 0 ? bottom - 2 : bottom + 2) : bottom;
		int i = quadCount * VERTICES_PER_QUAD * FLOATS_PER_VERTEX;
		i = putVertex(i, x0, y0, u0, v0, r, g, b, top);
		i = putVertex(i, x1, y1, u1, v1, r, g, b, rightTop);
		i = putVertex(i, x2, y2, u2, v2, r, g, b, bottom);
		putVertex(i, x3, y3, u3, v3, r, g, b, rightBottom);
		quadCount++;
	}

	private int putVertex(int i, float x, float y, float u, float v,
						  float r, float g, float b, float a)
	{
		vertices[i++] = x;
		vertices[i++] = y;
		vertices[i++] = u;
		vertices[i++] = v;
		vertices[i++] = r;
		vertices[i++] = g;
		vertices[i++] = b;
		vertices[i++] = a;
		return i;
	}

	public void end()
	{
		flush();
	}

	// All programs use the same attribute locations and direct buffer.
	// Other passes may replace the pointers between begin/end pairs.
	private void bindVertices()
	{
		int stride = FLOATS_PER_VERTEX * 4;
		buffer.position(0);
		GLES20.glVertexAttribPointer(ATTR_POS, 2, GLES20.GL_FLOAT, false, stride, buffer);
		GLES20.glEnableVertexAttribArray(ATTR_POS);
		buffer.position(2);
		GLES20.glVertexAttribPointer(ATTR_UV, 2, GLES20.GL_FLOAT, false, stride, buffer);
		GLES20.glEnableVertexAttribArray(ATTR_UV);
		buffer.position(4);
		GLES20.glVertexAttribPointer(ATTR_COLOR, 4, GLES20.GL_FLOAT, false, stride, buffer);
		GLES20.glEnableVertexAttribArray(ATTR_COLOR);
	}

	private void flush()
	{
		if (quadCount == 0 || currentTexture < 0) {
			quadCount = 0;
			return;
		}
		int vertexCount = quadCount * VERTICES_PER_QUAD;
		buffer.position(0);
		buffer.put(vertices, 0, vertexCount * FLOATS_PER_VERTEX);
		if (drawCalls == 0) bindVertices();
		GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, currentTexture);

		boolean lighting = lightTexture != 0 && activeProgram == program
			&& (blendMode == BLEND_LIGHT || blendMode == BLEND_LIT || blendMode == BLEND_LIT_BASE || blendMode == BLEND_LIT_BODY);
		boolean coverage = maskPass && blendMode == BLEND_LIGHT && activeProgram == program;
		if (coverage) {
			GLES20.glUseProgram(glowProgram);
			uploadProjection(glowProgram);
			GLES20.glUniform1i(uTexGlow, 0);
		}
		if (lighting) {
			GLES20.glUseProgram(lightProgram);
			GLES20.glUniformMatrix4fv(lightProjection, 1, false, screenSpace ? screenProjection : projection, 0);
			GLES20.glUniform1i(lightMode, blendMode == BLEND_LIGHT ? 1 : blendMode == BLEND_LIT_BASE ? 2 : blendMode == BLEND_LIT_BODY ? 3 : 0);
		}
		GLES20.glDrawElements(GLES20.GL_TRIANGLES, quadCount * INDICES_PER_QUAD, GLES20.GL_UNSIGNED_SHORT, indices);
		if (lighting || coverage) GLES20.glUseProgram(activeProgram);
		drawCalls++;
		quadCount = 0;
	}
}
