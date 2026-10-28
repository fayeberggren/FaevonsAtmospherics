package dev.faevon.atmospherics;

import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.core.BlockPos;
import net.minecraft.core.SectionPos;
import net.minecraft.util.Mth;
import net.minecraft.util.SimpleBitStorage;
import net.minecraft.world.level.LightLayer;
import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.lighting.LayerLightEventListener;
import net.minecraft.world.phys.Vec3;

// Copy of what the worker needs about the loaded chunks around the player, taken on the client thread a slice per
// tick and read only by the worker: the ground height of every column, and for chunks with block light near the
// surface, that light and the reflectance of each column's top block. LightPollution alternates two of these, so
// the arrays are reused without locking. Capturing is map lookups and array copies; all decoding happens on the
// worker.
final class LightSnapshot {
    private static final int MAX_RADIUS_CHUNKS = 32;
    // Sections copied per lit chunk: the highest non-empty section, four below it and one above. That covers the
    // outdoor ground of the chunk except for unusually deep valleys next to tall terrain.
    private static final int SECTIONS_BELOW_TOP = 4;
    private static final int SECTIONS_PER_CHUNK = SECTIONS_BELOW_TOP + 2;

    double eyeX;
    double eyeY;
    double eyeZ;
    int centreChunkX;
    int centreChunkZ;
    int radiusChunks;
    // Voxy's world for this level, or null; only VoxyFarField touches it.
    Object voxyWorld;
    // Ground heights of every loaded chunk in range, indexed by grid slot; heightPresent marks loaded slots.
    int heightBits;
    int minY;
    long[][] gridHeights = new long[0][];
    boolean[] heightPresent = new boolean[0];
    // Lit chunks only.
    int chunkCount;
    Chunk[] chunks = new Chunk[0];
    private int cursor;

    static final class Chunk {
        int x;
        int z;
        int lowestSectionY;
        int sectionCount;
        final boolean[] copied = new boolean[SECTIONS_PER_CHUNK];
        final byte[][] light = new byte[SECTIONS_PER_CHUNK][];
        // Reflectance of each column's top block, 0 to 255 for 0 to 1, index x + z * 16.
        final byte[] reflectance = new byte[256];

        DataLayer layer(int section) {
            return copied[section] ? new DataLayer(light[section]) : null;
        }
    }

    int side() {
        return 2 * radiusChunks + 1;
    }

    int totalChunks() {
        return side() * side();
    }

    // Ground-level heights of the grid slot's chunk: the first block above the highest motion-blocking block that
    // is not leaves, as vanilla's Heightmap.getFirstAvailable computes it. Null when the chunk is not loaded.
    SimpleBitStorage heights(int slot) {
        return heightPresent[slot] ? new SimpleBitStorage(heightBits, 256, gridHeights[slot]) : null;
    }

    int slotOf(int chunkX, int chunkZ) {
        int gx = chunkX - centreChunkX + radiusChunks;
        int gz = chunkZ - centreChunkZ + radiusChunks;
        return gx < 0 || gz < 0 || gx >= side() || gz >= side() ? -1 : gx + gz * side();
    }

    void begin(Vec3 eye, int renderDistance) {
        centreChunkX = SectionPos.blockToSectionCoord(Mth.floor(eye.x));
        centreChunkZ = SectionPos.blockToSectionCoord(Mth.floor(eye.z));
        radiusChunks = Math.min(renderDistance, MAX_RADIUS_CHUNKS);
        int total = totalChunks();
        if (chunks.length < total) {
            Chunk[] grown = new Chunk[total];
            System.arraycopy(chunks, 0, grown, 0, chunks.length);
            chunks = grown;
            long[][] heights = new long[total][];
            System.arraycopy(gridHeights, 0, heights, 0, gridHeights.length);
            gridHeights = heights;
            heightPresent = new boolean[total];
        }
        java.util.Arrays.fill(heightPresent, false);
        chunkCount = 0;
        cursor = 0;
    }

    // Captures up to `budget` chunks; returns true once every chunk in range has been visited.
    boolean captureSome(ClientLevel level, int budget) {
        LayerLightEventListener blockLight = level.getLightEngine().getLayerListener(LightLayer.BLOCK);
        int side = side();
        int end = Math.min(side * side, cursor + budget);
        for (; cursor < end; cursor++) {
            int chunkX = centreChunkX + cursor % side - radiusChunks;
            int chunkZ = centreChunkZ + cursor / side - radiusChunks;
            LevelChunk chunk = level.getChunkSource().getChunk(chunkX, chunkZ, ChunkStatus.FULL, false);
            if (chunk == null) {
                continue;
            }
            long[] raw = chunk.getOrCreateHeightmapUnprimed(Heightmap.Types.MOTION_BLOCKING_NO_LEAVES).getRawData();
            if (gridHeights[cursor] == null || gridHeights[cursor].length != raw.length) {
                gridHeights[cursor] = new long[raw.length];
            }
            System.arraycopy(raw, 0, gridHeights[cursor], 0, raw.length);
            heightPresent[cursor] = true;
            heightBits = Mth.ceillog2(chunk.getHeight() + 1);
            minY = chunk.getMinY();
            if (captureLight(level, chunk, blockLight)) {
                chunkCount++;
            }
        }
        return cursor >= side * side;
    }

    void finish(Vec3 eye, Object voxyWorld) {
        eyeX = eye.x;
        eyeY = eye.y;
        eyeZ = eye.z;
        this.voxyWorld = voxyWorld;
    }

    // Returns false when the chunk has no block light near its surface, so the slot is reused.
    private boolean captureLight(ClientLevel level, LevelChunk chunk, LayerLightEventListener blockLight) {
        int top = chunk.getHighestFilledSectionIndex();
        if (top < 0) {
            return false;
        }
        if (chunks[chunkCount] == null) {
            chunks[chunkCount] = new Chunk();
        }
        Chunk entry = chunks[chunkCount];
        int lowIndex = Math.max(0, top - SECTIONS_BELOW_TOP);
        int highIndex = Math.min(chunk.getSectionsCount() - 1, top + 1);
        entry.lowestSectionY = chunk.getSectionYFromSectionIndex(lowIndex);
        entry.sectionCount = highIndex - lowIndex + 1;
        boolean lit = false;
        for (int i = 0; i < entry.sectionCount; i++) {
            DataLayer layer = blockLight.getDataLayerData(SectionPos.of(chunk.getPos().x(), entry.lowestSectionY + i, chunk.getPos().z()));
            entry.copied[i] = false;
            // Homogeneous sections hold no individual light sources, so only varied ones are copied.
            if (layer == null || layer.isDefinitelyHomogenous()) {
                continue;
            }
            if (entry.light[i] == null) {
                entry.light[i] = new byte[DataLayer.SIZE];
            }
            System.arraycopy(layer.getData(), 0, entry.light[i], 0, DataLayer.SIZE);
            entry.copied[i] = true;
            lit = true;
        }
        if (!lit) {
            return false;
        }
        entry.x = chunk.getPos().x();
        entry.z = chunk.getPos().z();
        Heightmap ground = chunk.getOrCreateHeightmapUnprimed(Heightmap.Types.MOTION_BLOCKING_NO_LEAVES);
        BlockPos.MutableBlockPos pos = new BlockPos.MutableBlockPos();
        for (int z = 0; z < 16; z++) {
            for (int x = 0; x < 16; x++) {
                pos.set(entry.x * 16 + x, ground.getFirstAvailable(x, z) - 1, entry.z * 16 + z);
                entry.reflectance[x + z * 16] = (byte) Math.round(reflectance(chunk.getBlockState(pos).getMapColor(level, pos).col) * 255.0F);
            }
        }
        return true;
    }

    // Reflectance of a surface from its map colour: the colour's linear luminance scaled by 0.7, which gives white
    // (snow) 0.7, grass about 0.26 and water about 0.08, close to their real albedos.
    private static float reflectance(int rgb) {
        double r = linear((rgb >> 16 & 255) / 255.0);
        double g = linear((rgb >> 8 & 255) / 255.0);
        double b = linear((rgb & 255) / 255.0);
        return (float) Math.clamp(0.7 * (0.2126 * r + 0.7152 * g + 0.0722 * b), 0.02, 0.85);
    }

    private static double linear(double srgb) {
        return srgb <= 0.04045 ? srgb / 12.92 : Math.pow((srgb + 0.055) / 1.055, 2.4);
    }
}
