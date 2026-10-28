package dev.faevon.atmospherics;

import it.unimi.dsi.fastutil.longs.Long2DoubleMap;
import it.unimi.dsi.fastutil.longs.Long2DoubleOpenHashMap;
import me.cortex.voxy.common.world.WorldEngine;
import me.cortex.voxy.common.world.WorldSection;
import me.cortex.voxy.common.world.other.Mapper;
import me.cortex.voxy.commonImpl.WorldIdentifier;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.client.multiplayer.ClientLevel;

// Light beyond the loaded chunks, read from Voxy's level-of-detail copy of the world. Voxy stores a light byte per
// voxel, block light in the high nibble and sky light in the low one. At LOD level 2 a voxel is 4 blocks and light
// is averaged over voxels that are all air, so lit open ground stays visible. Lit voxels open to the sky are summed
// into bins whose positions LightPollution weighs against the player's current position.
final class VoxyFarField {
    private static final boolean VOXY_LOADED = FabricLoader.getInstance().isModLoaded("voxy");
    private static final int LEVEL = 2;
    private static final int VOXEL_BLOCKS = 1 << LEVEL;
    private static final int SECTION_BLOCKS = 32 * VOXEL_BLOCKS;
    static final int RADIUS_BLOCKS = 1536;
    private static final int BIN_BLOCKS = 16;
    // Sky light at least this high marks a voxel as open to the sky.
    private static final int OUTDOOR_SKY_LIGHT = 10;
    // Scales lit level-2 voxels to torch equivalents, so far light adds up on the same scale as the individual
    // sources counted in loaded chunks. Measured on a village of about 50 lights, whose lit level-2 voxels sum to
    // about 47 in brightness squared.
    private static final double TORCH_EQUIVALENT_PER_VOXEL = 1.0;

    // Bin centres (block coordinates) and their torch equivalents, plus counts for the diagnostic log.
    record Bins(double[] x, double[] z, double[] weight, int count, int sections, int litVoxels) {
        static final Bins NONE = new Bins(new double[0], new double[0], new double[0], 0, 0, 0);

        double total() {
            double total = 0.0;
            for (int i = 0; i < count; i++) {
                total += weight[i];
            }
            return total;
        }
    }

    private VoxyFarField() {
    }

    // Client thread: Voxy's engine for this level, or null when Voxy is absent or has none.
    static Object worldFor(ClientLevel level) {
        return VOXY_LOADED ? Scanner.engine(level) : null;
    }

    // Worker thread. Light inside the square of loaded chunks (half-width `loadedBlocks` around the centre) is
    // skipped, since LightPollution finds those lights exactly from the snapshot.
    static Bins measure(Object world, double centreX, double centreY, double centreZ, double loadedBlocks) {
        return world == null ? Bins.NONE : Scanner.INSTANCE.measure(world, centreX, centreY, centreZ, loadedBlocks);
    }

    // Holds every reference to Voxy, so its classes load only when Voxy is present. Used only by the worker
    // thread, which makes the reused voxel buffer safe.
    private static final class Scanner {
        static final Scanner INSTANCE = new Scanner();
        private final long[] voxels = new long[WorldSection.SECTION_VOLUME];

        static Object engine(ClientLevel level) {
            return WorldIdentifier.ofEngineNullable(level);
        }

        Bins measure(Object world, double centreX, double centreY, double centreZ, double loadedBlocks) {
            if (!(world instanceof WorldEngine engine) || !engine.isLive()) {
                return Bins.NONE;
            }
            engine.acquireRef();
            try {
                return scan(engine, centreX, centreY, centreZ, loadedBlocks);
            } catch (IllegalStateException e) {
                // The world was unloaded mid-scan.
                return Bins.NONE;
            } finally {
                engine.releaseRef();
            }
        }

        private Bins scan(WorldEngine engine, double centreX, double centreY, double centreZ, double loadedBlocks) {
            int sectionX = Math.floorDiv((int) Math.floor(centreX), SECTION_BLOCKS);
            int sectionY = Math.floorDiv((int) Math.floor(centreY), SECTION_BLOCKS);
            int sectionZ = Math.floorDiv((int) Math.floor(centreZ), SECTION_BLOCKS);
            int radius = RADIUS_BLOCKS / SECTION_BLOCKS;
            Long2DoubleOpenHashMap bins = new Long2DoubleOpenHashMap();
            int sections = 0;
            int litVoxels = 0;
            for (int sy = sectionY - 1; sy <= sectionY + 1; sy++) {
                for (int sz = sectionZ - radius; sz <= sectionZ + radius; sz++) {
                    for (int sx = sectionX - radius; sx <= sectionX + radius; sx++) {
                        double minX = sx * SECTION_BLOCKS - centreX;
                        double minZ = sz * SECTION_BLOCKS - centreZ;
                        if (minX >= -loadedBlocks && minX + SECTION_BLOCKS <= loadedBlocks && minZ >= -loadedBlocks && minZ + SECTION_BLOCKS <= loadedBlocks) {
                            continue;
                        }
                        WorldSection section = engine.acquireIfExists(LEVEL, sx, sy, sz);
                        if (section == null) {
                            continue;
                        }
                        try {
                            section.copyDataTo(voxels);
                        } finally {
                            section.release();
                        }
                        sections++;
                        for (int index = 0; index < voxels.length; index++) {
                            long voxel = voxels[index];
                            int light = Mapper.getLightId(voxel);
                            int block = light >> 4;
                            // Lit non-full blocks (lanterns, slabs) carry light too; the sky test keeps out caves.
                            if (block == 0 || (light & 15) < OUTDOOR_SKY_LIGHT) {
                                continue;
                            }
                            int x = (sx * 32 + (index & 31)) * VOXEL_BLOCKS;
                            int z = (sz * 32 + (index >> 5 & 31)) * VOXEL_BLOCKS;
                            if (Math.abs(x - centreX) < loadedBlocks && Math.abs(z - centreZ) < loadedBlocks) {
                                continue;
                            }
                            litVoxels++;
                            double brightness = block / 15.0;
                            long key = (long) Math.floorDiv(x, BIN_BLOCKS) << 32 | Math.floorDiv(z, BIN_BLOCKS) & 0xFFFFFFFFL;
                            bins.addTo(key, TORCH_EQUIVALENT_PER_VOXEL * brightness * brightness);
                        }
                    }
                }
            }
            int count = bins.size();
            double[] binX = new double[count];
            double[] binZ = new double[count];
            double[] weight = new double[count];
            int i = 0;
            for (Long2DoubleMap.Entry entry : bins.long2DoubleEntrySet()) {
                long key = entry.getLongKey();
                binX[i] = ((int) (key >> 32) + 0.5) * BIN_BLOCKS;
                binZ[i] = ((int) key + 0.5) * BIN_BLOCKS;
                weight[i] = entry.getDoubleValue();
                i++;
            }
            return new Bins(binX, binZ, weight, count, sections, litVoxels);
        }
    }
}
