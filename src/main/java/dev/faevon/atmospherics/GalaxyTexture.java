package dev.faevon.atmospherics;

import com.mojang.blaze3d.buffers.Std140Builder;
import com.mojang.blaze3d.systems.RenderSystem;
import com.mojang.renderpearl.api.GpuFormat;
import com.mojang.renderpearl.api.buffers.GpuBuffer;
import com.mojang.renderpearl.api.commands.CommandEncoder;
import com.mojang.renderpearl.api.commands.GpuQueryPool;
import com.mojang.renderpearl.api.commands.RenderPass;
import com.mojang.renderpearl.api.device.GpuDevice;
import com.mojang.renderpearl.api.pipeline.BindGroupLayout;
import com.mojang.renderpearl.api.pipeline.ColorTargetState;
import com.mojang.renderpearl.api.pipeline.PrimitiveTopology;
import com.mojang.renderpearl.api.pipeline.RenderPipeline;
import com.mojang.renderpearl.api.pipeline.UniformType;
import com.mojang.renderpearl.api.textures.AddressMode;
import com.mojang.renderpearl.api.textures.FilterMode;
import com.mojang.renderpearl.api.textures.GpuSampler;
import com.mojang.renderpearl.api.textures.GpuTexture;
import com.mojang.renderpearl.api.textures.GpuTextureView;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Optional;
import java.util.OptionalDouble;
import java.util.OptionalLong;
import net.minecraft.resources.Identifier;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

// A texture in galactic coordinates (galaxy_map.glsl), baked once on the GPU: the Milky Way, by ray-marching a model of
// the Galaxy (galaxy_bake.fsh), or the named dark clouds in front of it (dark_nebula_bake.fsh), which are costly to work
// out per pixel. The Milky Way's bake takes a few seconds of GPU time, so a bake is spread over frames
// in small tiles: the coarsest mip level first, so a soft Milky Way shows within a few frames and sharpens as each
// finer level completes. Every level is baked directly rather than filtered down from the next, so each holds the
// detail its texels can resolve. The tiles drawn per frame are timed with GPU timestamps and kept within a small
// share of the frame.
final class GalaxyTexture implements AutoCloseable {
    private static final Logger LOGGER = LoggerFactory.getLogger("Faevon's Atmospherics");
    // At 8192 x 2048 a texel at the galactic plane is about 0.044 degrees, a little coarser than a pixel at a normal
    // field of view; the sky shader adds finer detail when zoomed in.
    static final int WIDTH = 8192;
    static final int HEIGHT = 2048;
    // Level 5 is 256 x 64, which bakes in a few frames.
    private static final int LEVELS = 6;
    // Must match GALAXY_LATITUDE_K in galaxy_map.glsl.
    private static final double LATITUDE_K = 2.18;
    private static final int TILE = 32;
    private static final int MAX_TILES_PER_FRAME = 1024;
    // GPU time per frame spent baking.
    private static final double BUDGET_NANOS = 2.5E6;
    // Frames whose timestamps may still be in flight.
    private static final int TIMING_SLOTS = 4;
    // Without timestamp results (unsupported, or never available), a fixed rate that is safe on a slow GPU.
    private static final int UNTIMED_TILES_PER_FRAME = 4;

    private static final BindGroupLayout BAKE_UNIFORMS = BindGroupLayout.builder().withUniform("GalaxyBake", UniformType.UNIFORM_BUFFER).build();
    private static final RenderPipeline MILKY_WAY_PIPELINE = bakePipeline("galaxy_bake");
    private static final RenderPipeline DARK_NEBULA_PIPELINE = bakePipeline("dark_nebula_bake");

    private final String name;
    private final RenderPipeline pipeline;
    private final GpuTexture texture;
    private final GpuTextureView[] targets = new GpuTextureView[LEVELS];
    private final GpuBuffer[] levelUniforms = new GpuBuffer[LEVELS];
    private final GpuSampler sampler;
    // Covers the finest completed level and all coarser ones; null until the coarsest level is done.
    private GpuTextureView sampled;

    private int level = LEVELS - 1;
    private int nextTile;
    private int tilesPerFrame = 1;
    private GpuQueryPool timestamps;
    private final int[] slotTiles = new int[TIMING_SLOTS];
    private int frame;
    private int framesWithoutTiming;
    private final long startNanos = System.nanoTime();
    private long gpuNanos;
    private int timedFrames;

    static GalaxyTexture milkyWay() {
        return new GalaxyTexture("Milky Way", MILKY_WAY_PIPELINE);
    }

    static GalaxyTexture darkNebulae() {
        return new GalaxyTexture("dark nebulae", DARK_NEBULA_PIPELINE);
    }

    // Every bake shares the full-screen triangle of galaxy_bake.vsh and the GalaxyBake uniforms.
    private static RenderPipeline bakePipeline(String fragmentShader) {
        return RenderPipeline.builder()
                .withBindGroupLayout(BAKE_UNIFORMS)
                .withLocation(Identifier.fromNamespaceAndPath("faevons_atmospherics", "pipeline/" + fragmentShader))
                .withVertexShader(Identifier.fromNamespaceAndPath("faevons_atmospherics", "core/galaxy_bake"))
                .withFragmentShader(Identifier.fromNamespaceAndPath("faevons_atmospherics", "core/" + fragmentShader))
                .withColorTargetState(new ColorTargetState(Optional.empty(), GpuFormat.RGBA16_FLOAT, ColorTargetState.WRITE_ALL))
                .withCull(false)
                .withPrimitiveTopology(PrimitiveTopology.TRIANGLES)
                .build();
    }

    private GalaxyTexture(String name, RenderPipeline pipeline) {
        this.name = name;
        this.pipeline = pipeline;
        GpuDevice device = RenderSystem.getDevice();
        texture = device.createTexture("Night sky " + name, GpuTexture.USAGE_TEXTURE_BINDING | GpuTexture.USAGE_RENDER_ATTACHMENT,
                GpuFormat.RGBA16_FLOAT, WIDTH, HEIGHT, 1, LEVELS);
        for (int i = 0; i < LEVELS; i++) {
            targets[i] = device.createTextureView(texture, i, 1);
            int height = texture.getHeight(i);
            // Angular height of a texel at the galactic plane: b = 90 sinh(K (2v - 1)) / sinh(K) has slope
            // 180 K / sinh(K) degrees per unit v there.
            double texelAngle = Math.toRadians(180.0 * LATITUDE_K / Math.sinh(LATITUDE_K) / height);
            ByteBuffer data = Std140Builder.intoBuffer(ByteBuffer.allocateDirect(16).order(ByteOrder.nativeOrder()))
                    .putVec4(texture.getWidth(i), height, (float) texelAngle, 0.0F)
                    .get();
            levelUniforms[i] = device.createBuffer(() -> "Night sky " + name + " bake", GpuBuffer.USAGE_UNIFORM, data);
        }
        // Longitude wraps; latitude ends at the poles.
        sampler = device.createSampler(AddressMode.REPEAT, AddressMode.CLAMP_TO_EDGE, FilterMode.LINEAR, FilterMode.LINEAR, 1, OptionalDouble.empty());
        try {
            timestamps = device.createTimestampQueryPool(2 * TIMING_SLOTS);
        } catch (RuntimeException e) {
            timestamps = null;
        }
    }

    boolean ready() {
        return sampled != null;
    }

    // True until every level is baked.
    boolean baking() {
        return level >= 0;
    }

    GpuTextureView view() {
        return sampled;
    }

    GpuSampler sampler() {
        return sampler;
    }

    // Bakes this frame's share of tiles. Called on the render thread outside any render pass.
    void bakeSome() {
        if (level < 0) {
            return;
        }
        adjustRate();
        int width = texture.getWidth(level);
        int height = texture.getHeight(level);
        int tilesAcross = (width + TILE - 1) / TILE;
        int tileCount = tilesAcross * ((height + TILE - 1) / TILE);
        int count = Math.min(tilesPerFrame, tileCount - nextTile);

        int slot = frame % TIMING_SLOTS;
        CommandEncoder encoder = RenderSystem.getDevice().createCommandEncoder();
        if (timestamps != null) {
            encoder.writeTimestamp(timestamps, 2 * slot);
        }
        try (RenderPass pass = encoder.createRenderPass(() -> "Night sky " + name + " bake", targets[level], Optional.empty())) {
            pass.setPipeline(RenderSystem.getCompiledPipeline(pipeline));
            pass.setUniform("GalaxyBake", levelUniforms[level]);
            for (int i = 0; i < count; i++) {
                int tile = nextTile + i;
                int x = (tile % tilesAcross) * TILE;
                int y = (tile / tilesAcross) * TILE;
                pass.enableScissor(x, y, Math.min(TILE, width - x), Math.min(TILE, height - y));
                pass.draw(3, 1, 0, 0);
            }
        }
        if (timestamps != null) {
            encoder.writeTimestamp(timestamps, 2 * slot + 1);
        }
        slotTiles[slot] = count;
        frame++;
        nextTile += count;

        if (nextTile >= tileCount) {
            if (sampled != null) {
                sampled.close();
            }
            sampled = RenderSystem.getDevice().createTextureView(texture, level, LEVELS - level);
            level--;
            nextTile = 0;
            if (level < 0) {
                finishBake();
                LOGGER.info("Faevon's Atmospherics: {} baked ({} x {}, {} levels) in {} s over {} frames{}", name, WIDTH, HEIGHT, LEVELS,
                        String.format("%.1f", (System.nanoTime() - startNanos) / 1.0E9), frame,
                        timedFrames > 0 ? String.format(", %.2f ms of GPU time per frame", gpuNanos / 1.0E6 / timedFrames) : "");
            }
        }
    }

    // Sets the tile rate from the oldest frame's timing, which has had the most time to complete.
    private void adjustRate() {
        if (timestamps == null) {
            tilesPerFrame = UNTIMED_TILES_PER_FRAME;
            return;
        }
        if (frame < TIMING_SLOTS) {
            return;
        }
        int slot = frame % TIMING_SLOTS;
        OptionalLong start = timestamps.getValue(2 * slot);
        OptionalLong end = timestamps.getValue(2 * slot + 1);
        if (start.isEmpty() || end.isEmpty() || slotTiles[slot] == 0) {
            // Results this late mean the timing cannot be relied on; bake at the safe rate meanwhile.
            if (++framesWithoutTiming > 2 * TIMING_SLOTS) {
                tilesPerFrame = UNTIMED_TILES_PER_FRAME;
            }
            return;
        }
        framesWithoutTiming = 0;
        gpuNanos += end.getAsLong() - start.getAsLong();
        timedFrames++;
        double perTile = Math.max(end.getAsLong() - start.getAsLong(), 1L) / (double) slotTiles[slot];
        // Neighbouring tiles cost about the same, but the cost changes across the sky, so the rate follows the latest
        // measurement and never more than doubles at once.
        int fitting = (int) Math.floor(BUDGET_NANOS / perTile);
        tilesPerFrame = Math.clamp(fitting, 1, Math.min(2 * tilesPerFrame, MAX_TILES_PER_FRAME));
    }

    private void finishBake() {
        for (GpuBuffer buffer : levelUniforms) {
            buffer.close();
        }
        for (GpuTextureView target : targets) {
            target.close();
        }
        if (timestamps != null) {
            timestamps.close();
            timestamps = null;
        }
    }

    @Override
    public void close() {
        if (level >= 0) {
            finishBake();
        }
        if (sampled != null) {
            sampled.close();
        }
        sampler.close();
        texture.close();
    }
}
