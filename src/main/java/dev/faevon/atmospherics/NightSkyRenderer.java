package dev.faevon.atmospherics;

import com.mojang.blaze3d.buffers.Std140Builder;
import com.mojang.blaze3d.buffers.Std140SizeCalculator;
import com.mojang.blaze3d.systems.RenderSystem;
import com.mojang.blaze3d.vertex.DefaultVertexFormat;
import com.mojang.renderpearl.api.buffers.GpuBuffer;
import com.mojang.renderpearl.api.buffers.GpuBufferSlice;
import com.mojang.renderpearl.api.commands.RenderPass;
import com.mojang.renderpearl.api.pipeline.BindGroupLayout;
import com.mojang.renderpearl.api.pipeline.BlendFactor;
import com.mojang.renderpearl.api.pipeline.BlendFunction;
import com.mojang.renderpearl.api.pipeline.ColorTargetState;
import com.mojang.renderpearl.api.pipeline.PrimitiveTopology;
import com.mojang.renderpearl.api.pipeline.RenderPipeline;
import com.mojang.renderpearl.api.pipeline.UniformType;
import java.util.concurrent.CompletableFuture;
import net.minecraft.client.Camera;
import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.client.renderer.BindGroupLayouts;
import net.minecraft.client.renderer.MappableRingBuffer;
import net.minecraft.client.renderer.state.level.SkyRenderState;
import net.minecraft.resources.Identifier;
import net.minecraft.world.effect.MobEffects;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.level.material.FogType;
import org.joml.Matrix4f;
import org.joml.Vector3f;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

// Draws the night sky inside vanilla's sky pass: one dome draw for the Milky Way, faint sky features and
// light-pollution glow, one draw for the deep-sky objects, and one for the star field. All buffers are static; the
// Milky Way is baked into a texture once (GalaxyTexture). Per frame the CPU only
// computes a handful of angles and writes one small uniform block; twinkle, fading and the Milky Way are
// evaluated on the GPU.
public final class NightSkyRenderer {
    private static final Logger LOGGER = LoggerFactory.getLogger("Faevon's Atmospherics");
    // Twinkle frequencies are quantised to this period so the phase stays continuous when the clock wraps.
    private static final float TIME_WRAP_SECONDS = 3600.0F;
    private static final long TIME_WRAP_NANOS = (long) TIME_WRAP_SECONDS * 1_000_000_000L;
    // The renderer stays idle while the sun is higher than this; twilight fading is done per pixel below it.
    private static final float SUN_ALTITUDE_CUTOFF_DEGREES = 8.0F;
    private static final long NIGHT_WRAP = 4096L;

    // Adds light without touching the framebuffer's alpha.
    private static final BlendFunction ADD_COLOR = new BlendFunction(BlendFactor.ONE, BlendFactor.ONE, BlendFactor.ZERO, BlendFactor.ONE);
    private static final BindGroupLayout NIGHT_SKY_UNIFORMS = BindGroupLayout.builder().withUniform("NightSky", UniformType.UNIFORM_BUFFER).build();
    private static final BindGroupLayout GALAXY_SAMPLER = BindGroupLayout.builder().withUniform("GalaxySampler", UniformType.COMBINED_IMAGE_SAMPLER).build();
    private static final BindGroupLayout DARK_NEBULA_SAMPLER = BindGroupLayout.builder().withUniform("DarkNebulaSampler", UniformType.COMBINED_IMAGE_SAMPLER).build();
    private static final BindGroupLayout DEEP_SKY_UNIFORMS = BindGroupLayout.builder().withUniform("DeepSky", UniformType.UNIFORM_BUFFER).build();
    private static final int UNIFORM_SIZE = clusterUniformSize(new Std140SizeCalculator().putMat4f().putMat4f().putVec4().putVec4().putVec4().putVec4()).get();

    private static final RenderPipeline DOME_PIPELINE = pipeline("night_sky", PrimitiveTopology.TRIANGLES)
            .withVertexBinding(0, DefaultVertexFormat.POSITION)
            .withBindGroupLayout(GALAXY_SAMPLER)
            .withBindGroupLayout(DARK_NEBULA_SAMPLER)
            .build();
    // One quad per object, built from the vertex index; no vertex buffer.
    private static final RenderPipeline DEEP_SKY_PIPELINE = pipeline("deep_sky", PrimitiveTopology.TRIANGLES)
            .withBindGroupLayout(DEEP_SKY_UNIFORMS)
            .withShaderDefine("DEEP_SKY_COUNT", DeepSkyObjects.COUNT)
            .build();
    private static final RenderPipeline STAR_PIPELINE = pipeline("stars", PrimitiveTopology.QUADS)
            .withVertexBinding(0, DefaultVertexFormat.POSITION_TEX_COLOR)
            .withBindGroupLayout(GALAXY_SAMPLER)
            .withShaderDefine("MAG_MIN", SkyMeshes.MAG_MIN)
            .withShaderDefine("MAG_MAX", SkyMeshes.MAG_MAX)
            .build();

    private static CompletableFuture<SkyMeshes> pendingMeshes;
    private static boolean failed;
    private static GalaxyTexture galaxy;
    private static GalaxyTexture darkNebulae;
    private static boolean darkNebulaeBakeTurn;
    private static GpuBuffer starBuffer;
    private static int starIndexCount;
    private static GpuBuffer domeBuffer;
    private static int domeVertexCount;
    private static GpuBuffer deepSkyBuffer;
    private static MappableRingBuffer uniforms;
    private static RenderSystem.AutoStorageIndexBuffer quadIndices;
    private static boolean drawThisFrame;

    private static long lastFrameNanos;
    private static final ClusterFader clusters = new ClusterFader();

    private static final Matrix4f celestialToWorld = new Matrix4f();
    private static final Vector3f sun = new Vector3f();
    private static final Vector3f moon = new Vector3f();

    private NightSkyRenderer() {
    }

    // The glare lamps and the skyglow grid (four values per vec4) follow the fixed part of the uniform block.
    private static Std140SizeCalculator clusterUniformSize(Std140SizeCalculator size) {
        for (int i = 0; i < LightPollution.MAX_NEAR + Skyglow.SIZE / 4; i++) {
            size.putVec4();
        }
        return size;
    }

    private static RenderPipeline.Builder pipeline(String name, PrimitiveTopology topology) {
        Identifier shader = Identifier.fromNamespaceAndPath("faevons_atmospherics", "core/" + name);
        return RenderPipeline.builder()
                .withBindGroupLayout(BindGroupLayouts.GLOBALS)
                .withBindGroupLayout(BindGroupLayouts.PROJECTION)
                .withBindGroupLayout(BindGroupLayouts.DYNAMIC_TRANSFORMS)
                .withBindGroupLayout(BindGroupLayouts.FOG)
                .withBindGroupLayout(NIGHT_SKY_UNIFORMS)
                .withLocation(Identifier.fromNamespaceAndPath("faevons_atmospherics", "pipeline/" + name))
                .withVertexShader(shader)
                .withFragmentShader(shader)
                .withShaderDefine("TIME_WRAP_SECONDS", TIME_WRAP_SECONDS)
                .withShaderDefine("MAX_GLARE_LAMPS", LightPollution.MAX_NEAR)
                .withShaderDefine("SKYGLOW_AZIMUTHS", Skyglow.AZIMUTHS)
                .withShaderDefine("SKYGLOW_ROWS", Skyglow.ROWS)
                .withColorTargetState(new ColorTargetState(ADD_COLOR))
                .withCull(false)
                .withPrimitiveTopology(topology);
    }

    // False while a shader pack owns the sky; vanilla's stars are then left alone.
    public static boolean ownsSky() {
        return !failed && !IrisCompat.shaderPackInUse();
    }

    // Called at the start of SkyRenderer.render, before its render pass opens.
    public static void prepare(SkyRenderState state) {
        drawThisFrame = false;
        if (state.skybox != DimensionType.Skybox.OVERWORLD || !ownsSky() || !resourcesReady()) {
            return;
        }
        // The galaxy keeps baking by day, so it is usually complete by nightfall. The two bakes take turns, so each
        // frame's bake stays within one budget; the dark clouds are quick and finish early.
        try {
            darkNebulaeBakeTurn = !darkNebulaeBakeTurn;
            if (darkNebulae.baking() && (darkNebulaeBakeTurn || !galaxy.baking())) {
                darkNebulae.bakeSome();
            } else {
                galaxy.bakeSome();
            }
        } catch (RuntimeException e) {
            fail("baking the sky maps failed", e);
            return;
        }
        if (!galaxy.ready() || !darkNebulae.ready()) {
            return;
        }
        Camera camera = Minecraft.getInstance().gameRenderer.mainCamera();
        if (camera.getFluidInCamera() != FogType.NONE
                || camera.entity() instanceof LivingEntity living && (living.hasEffect(MobEffects.BLINDNESS) || living.hasEffect(MobEffects.DARKNESS))) {
            return;
        }
        SkyFrames.bodyDirection(state.sunAngle, sun);
        if (Math.toDegrees(Math.asin(sun.y)) > SUN_ALTITUDE_CUTOFF_DEGREES) {
            return;
        }
        long now = System.nanoTime();
        clusters.update(LightPollution.latest(), Math.clamp((now - lastFrameNanos) / 1.0E9F, 0.0F, 1.0F));
        lastFrameNanos = now;
        SkyFrames.bodyDirection(state.moonAngle, moon);
        // MoonPhase runs FULL_MOON (0) to NEW_MOON (4) and back in 45 degree steps of phase angle.
        int phaseStep = state.moonPhase.ordinal();
        float moonPhaseAngle = 45.0F * Math.min(phaseStep, 8 - phaseStep);
        var cameraPosition = camera.position();
        float seconds = (System.nanoTime() % TIME_WRAP_NANOS) / 1.0E9F;
        // The in-game day picks which nights have a meteor shower; wrapped to keep shader hashes precise.
        ClientLevel level = Minecraft.getInstance().level;
        long clock = level == null ? 0L : level.getOverworldClockTime();
        float night = (float) Math.floorMod(Math.floorDiv(clock, 24000L), NIGHT_WRAP);

        uniforms.rotate();
        try (GpuBufferSlice.MappedView view = uniforms.currentBuffer().map(false, true)) {
            Std140Builder builder = Std140Builder.intoBuffer(view.data());
            builder.putMat4f(SkyFrames.celestialToWorld(state.starAngle + SkyFrames.seasonAngle(clock), celestialToWorld))
                    .putMat4f(SkyFrames.CELESTIAL_TO_GALACTIC)
                    .putVec4(sun.x, sun.y, sun.z, 0.0F)
                    .putVec4(moon.x, moon.y, moon.z, 0.0F)
                    .putVec4(seconds, state.rainBrightness, 0.0F, night)
                    .putVec4(0.0F, moonPhaseAngle, clusters.glareCount(), 0.0F);
            clusters.writeGlare(builder, cameraPosition.x, cameraPosition.y, cameraPosition.z);
            clusters.writeSkyglow(builder);
        }
        drawThisFrame = true;
    }

    // Called inside SkyRenderer.render's pass, after the sky colour and the sunrise fan.
    public static void draw(RenderPass pass) {
        if (!drawThisFrame) {
            return;
        }
        drawThisFrame = false;
        GpuBufferSlice transforms = RenderSystem.getDynamicUniforms().writeTransform(RenderSystem.getModelViewMatrixCopy());
        GpuBuffer skyUniforms = uniforms.currentBuffer();
        pass.pushDebugGroup(() -> "Night sky");

        pass.setPipeline(RenderSystem.getCompiledPipeline(DOME_PIPELINE));
        RenderSystem.bindDefaultUniforms(pass);
        pass.setUniform("DynamicTransforms", transforms);
        pass.setUniform("NightSky", skyUniforms);
        pass.setUniform("GalaxySampler", galaxy.view(), galaxy.sampler());
        pass.setUniform("DarkNebulaSampler", darkNebulae.view(), darkNebulae.sampler());
        pass.setVertexBuffer(0, domeBuffer.slice());
        pass.draw(domeVertexCount, 1, 0, 0);

        pass.setPipeline(RenderSystem.getCompiledPipeline(DEEP_SKY_PIPELINE));
        RenderSystem.bindDefaultUniforms(pass);
        pass.setUniform("DynamicTransforms", transforms);
        pass.setUniform("NightSky", skyUniforms);
        pass.setUniform("DeepSky", deepSkyBuffer);
        pass.draw(6 * DeepSkyObjects.COUNT, 1, 0, 0);

        GpuBuffer indices = quadIndices.getBuffer(starIndexCount);
        pass.setPipeline(RenderSystem.getCompiledPipeline(STAR_PIPELINE));
        RenderSystem.bindDefaultUniforms(pass);
        pass.setUniform("DynamicTransforms", transforms);
        pass.setUniform("NightSky", skyUniforms);
        pass.setUniform("GalaxySampler", galaxy.view(), galaxy.sampler());
        pass.setVertexBuffer(0, starBuffer.slice());
        pass.setIndexBuffer(indices, quadIndices.type());
        pass.drawIndexed(starIndexCount, 1, 0, 0, 0);

        pass.popDebugGroup();
    }

    // Gives the sky back to vanilla for the rest of the session.
    private static void fail(String what, RuntimeException e) {
        failed = true;
        LOGGER.error("Faevon's Atmospherics: {}; vanilla stars stay in place", what, e);
    }

    // The star field is generated on the worker; until it arrives the night sky is simply not drawn.
    private static boolean resourcesReady() {
        if (starBuffer != null) {
            return true;
        }
        if (pendingMeshes == null) {
            pendingMeshes = CompletableFuture.supplyAsync(SkyMeshes::build, Worker.EXECUTOR);
            return false;
        }
        if (!pendingMeshes.isDone()) {
            return false;
        }
        try (SkyMeshes meshes = pendingMeshes.join()) {
            var device = RenderSystem.getDevice();
            starBuffer = device.createBuffer(() -> "Night sky stars", GpuBuffer.USAGE_VERTEX, meshes.stars().data().vertexBuffer());
            starIndexCount = meshes.stars().data().drawState().indexCount();
            domeBuffer = device.createBuffer(() -> "Night sky dome", GpuBuffer.USAGE_VERTEX, meshes.dome().data().vertexBuffer());
            domeVertexCount = meshes.dome().data().drawState().vertexCount();
            deepSkyBuffer = device.createBuffer(() -> "Night sky deep-sky objects", GpuBuffer.USAGE_UNIFORM, DeepSkyObjects.uniformData());
        } catch (RuntimeException e) {
            fail("building the star field failed", e);
            return false;
        } finally {
            pendingMeshes = null;
        }
        try {
            galaxy = GalaxyTexture.milkyWay();
            darkNebulae = GalaxyTexture.darkNebulae();
        } catch (RuntimeException e) {
            fail("creating the Milky Way texture failed", e);
            return false;
        }
        uniforms = new MappableRingBuffer(() -> "Night sky uniforms", GpuBuffer.USAGE_UNIFORM | GpuBuffer.USAGE_MAP_WRITE, UNIFORM_SIZE);
        quadIndices = RenderSystem.getSequentialBuffer(PrimitiveTopology.QUADS);
        lastFrameNanos = System.nanoTime();
        return true;
    }
}
