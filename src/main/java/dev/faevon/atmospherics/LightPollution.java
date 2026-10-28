package dev.faevon.atmospherics;

import it.unimi.dsi.fastutil.longs.Long2ObjectMap;
import it.unimi.dsi.fastutil.longs.Long2ObjectOpenHashMap;
import it.unimi.dsi.fastutil.longs.LongOpenHashSet;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicBoolean;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.util.SimpleBitStorage;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.level.ClipContext;
import net.minecraft.world.level.chunk.DataLayer;
import net.minecraft.world.phys.HitResult;
import net.minecraft.world.phys.Vec3;
import net.minecraft.world.phys.shapes.CollisionContext;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

// The lights around the player and the skyglow they make, worked out on the worker thread in two stages:
// - Discovery, about once a second: the client thread fills a LightSnapshot a slice per tick, and the worker finds
//   the light sources in it, how much open sky each lamp sees, how much light the lit ground reflects upward, and
//   adds Voxy's far light. Lights do not move, so this can be slow.
// - Every tick: the worker groups the light around the player's current position into at most MAX_CLUSTERS
//   clusters and computes the skyglow grid with Garstang's scattering model (Skyglow).
// The client thread also checks which nearby lamps the eye can actually see, for glare. The render thread fades the
// published result in and places the glare sources relative to the camera each frame.
public final class LightPollution {
    private static final Logger LOGGER = LoggerFactory.getLogger("Faevon's Atmospherics");
    private static final int DISCOVERY_TICKS = 20;
    private static final int SIGHT_CHECK_TICKS = 4;

    // A block-light cell is a source when it is a local maximum at least this bright. Torches give 14, lanterns,
    // glowstone and lava 15; dim decorative light (glow lichen, redstone torches) is ignored. At section edges,
    // where neighbours are not visible, a brighter source is required.
    private static final int SOURCE_LIGHT = 11;
    private static final int EDGE_SOURCE_LIGHT = 14;
    // How strongly each equally lit neighbour reduces a source's share, so a lava pool weighs like a few lamps.
    private static final double PLATEAU_WEIGHT = 1.5;
    // Luminous flux of a light-level-15 source, like a real lantern or torch; other levels scale with the square of
    // their level. One block is one metre.
    static final double LAMP_LUMENS = 500.0;
    // A bare lamp sends half its light upward; how much of that escapes depends on the open sky it sees.
    private static final double UPWARD_SHARE = 0.5;
    // Light from lamps that cannot see the sky still escapes through windows and doorways and off lit walls and roofs:
    // this share of the light the sky does not take directly.
    private static final double ESCAPE_SHARE = 0.05;
    // The sky a lamp sees is sampled with rays at these elevations (equal solid-angle bands) and azimuths, tested
    // against the ground height of the columns they cross out to SKY_RAY_REACH blocks.
    private static final double[] SKY_RAY_ELEVATIONS = {Math.asin(0.125), Math.asin(0.375), Math.asin(0.625), Math.asin(0.875)};
    private static final int SKY_RAY_AZIMUTHS = 8;
    private static final int SKY_RAY_REACH = 24;
    // Far light from Voxy splits into direct and reflected light like the loaded lamps did, or like this when
    // there are none.
    private static final double DEFAULT_DIRECT_SHARE = 0.25;
    private static final double DEFAULT_REFLECTED_SHARE = 0.1;

    static final int MAX_CLUSTERS = 24;
    // Lamps this close are clusters of their own (they cause glare); at most this many of them.
    static final int MAX_NEAR = 10;
    private static final double NEAR_METRES = 64.0;
    // Further light is gathered into world-aligned cells, coarser with distance.
    private static final double FINE_CELL_LIMIT_METRES = 256.0;
    private static final int NEAR_CELL_METRES = 16;
    private static final int FINE_CELL_METRES = 32;
    private static final int COARSE_CELL_METRES = 128;
    // Voxy's far light is re-read after moving this far or after this long.
    private static final double FAR_FIELD_MOVE_BLOCKS = 192.0;
    private static final long FAR_FIELD_MAX_AGE_NANOS = 60_000_000_000L;
    // Altitudes in the scattering model are measured from this height, roughly the overworld's ground level.
    static final double GROUND_LEVEL = 63.0;
    private static final long LOG_INTERVAL_NANOS = 5_000_000_000L;

    // Glare sources in world coordinates (key identifies the same lamp from tick to tick; lumens are zero for lamps
    // the eye cannot see), and the skyglow grid (cd/m^2, see Skyglow) for the eye position of this tick.
    public record Sky(long[] key, double[] x, double[] y, double[] z, double[] lumens, int count, float[] skyglow) {
        static final Sky NONE = new Sky(new long[0], new double[0], new double[0], new double[0], new double[0], 0, new float[Skyglow.SIZE]);
    }

    // Discovered light. Lamps: position, total lumens, lumens sent directly to the open sky. Ground: lit columns
    // open to the sky with the lumens they reflect upward. Plus Voxy's far light and how loaded light splits.
    private record Lights(double[] x, double[] y, double[] z, double[] lumens, double[] direct, int count,
                          double[] groundX, double[] groundY, double[] groundZ, double[] reflected, int groundCount,
                          VoxyFarField.Bins far, double directShare, double reflectedShare) {
        static final Lights NONE = new Lights(new double[0], new double[0], new double[0], new double[0], new double[0], 0,
                new double[0], new double[0], new double[0], new double[0], 0, VoxyFarField.Bins.NONE, DEFAULT_DIRECT_SHARE, DEFAULT_REFLECTED_SHARE);
    }

    private record Eye(double x, double y, double z) {
    }

    private static final AtomicBoolean DISCOVERING = new AtomicBoolean();
    private static final AtomicBoolean EVALUATING = new AtomicBoolean();
    private static LightSnapshot filling = new LightSnapshot();
    private static LightSnapshot analysing = new LightSnapshot();
    private static boolean capturing;
    private static int sightCheckTicks;
    private static volatile Eye eye;
    private static volatile Lights lights = Lights.NONE;
    private static volatile Sky latest = Sky.NONE;
    // Keys of nearby lamps in the eye's line of sight, from the client thread's checks.
    private static volatile LongOpenHashSet visibleLamps = new LongOpenHashSet();

    // Worker-only state.
    private static VoxyFarField.Bins farBins = VoxyFarField.Bins.NONE;
    private static Object farWorld;
    private static double farFieldX = Double.NaN;
    private static double farFieldZ = Double.NaN;
    private static long farFieldNanos;
    private static long lastLogNanos;
    private static String lastLog = "";
    // The last skyglow grid and what it was computed for; reused while the eye has not moved and the lights are the
    // same, which is most of the time when standing still.
    private static float[] lastSkyglow;
    private static Lights lastSkyglowLights;
    private static double lastSkyglowX;
    private static double lastSkyglowY;
    private static double lastSkyglowZ;
    private static final double SKYGLOW_REUSE_METRES = 0.2;

    private LightPollution() {
    }

    public static Sky latest() {
        return latest;
    }

    // Client thread, once per tick.
    public static void tick(Minecraft minecraft) {
        Entity camera = minecraft.getCameraEntity();
        if (minecraft.level == null || camera == null) {
            capturing = false;
            return;
        }
        Vec3 eyePosition = camera.getEyePosition();
        eye = new Eye(eyePosition.x, eyePosition.y, eyePosition.z);
        if (--sightCheckTicks <= 0) {
            sightCheckTicks = SIGHT_CHECK_TICKS;
            checkSight(minecraft, eyePosition);
        }
        if (!EVALUATING.getAndSet(true)) {
            Worker.EXECUTOR.execute(LightPollution::evaluate);
        }

        if (!capturing) {
            filling.begin(eyePosition, minecraft.options.getEffectiveRenderDistance());
            capturing = true;
        }
        int budget = (filling.totalChunks() + DISCOVERY_TICKS - 1) / DISCOVERY_TICKS;
        if (!filling.captureSome(minecraft.level, budget) || DISCOVERING.get()) {
            return;
        }
        filling.finish(eyePosition, VoxyFarField.worldFor(minecraft.level));
        LightSnapshot ready = filling;
        filling = analysing;
        analysing = ready;
        capturing = false;
        DISCOVERING.set(true);
        Worker.EXECUTOR.execute(() -> discover(ready));
    }

    // Raycasts from the eye to each nearby lamp of the last result, so lamps behind walls cause no glare.
    private static void checkSight(Minecraft minecraft, Vec3 eyePosition) {
        Sky sky = latest;
        LongOpenHashSet visible = new LongOpenHashSet();
        for (int i = 0; i < sky.count(); i++) {
            Vec3 toLamp = new Vec3(sky.x()[i], sky.y()[i], sky.z()[i]).subtract(eyePosition);
            double length = toLamp.length();
            if (length < 1.0) {
                visible.add(sky.key()[i]);
                continue;
            }
            // Stop short of the lamp's own block.
            Vec3 end = eyePosition.add(toLamp.scale((length - 0.8) / length));
            HitResult hit = minecraft.level.clip(new ClipContext(eyePosition, end, ClipContext.Block.VISUAL, ClipContext.Fluid.NONE, CollisionContext.empty()));
            if (hit.getType() == HitResult.Type.MISS) {
                visible.add(sky.key()[i]);
            }
        }
        visibleLamps = visible;
    }

    private static void discover(LightSnapshot snapshot) {
        try {
            lights = findLights(snapshot, farField(snapshot));
        } catch (RuntimeException e) {
            LOGGER.error("Faevon's Atmospherics: finding light sources failed", e);
        } finally {
            DISCOVERING.set(false);
        }
    }

    private static Lights findLights(LightSnapshot snapshot, VoxyFarField.Bins far) {
        GroundHeights ground = new GroundHeights(snapshot);
        Growing lamps = new Growing(5);
        Growing lit = new Growing(4);
        double totalLumens = 0.0;
        double totalDirect = 0.0;
        double totalReflected = 0.0;
        for (int c = 0; c < snapshot.chunkCount; c++) {
            LightSnapshot.Chunk chunk = snapshot.chunks[c];
            for (int section = 0; section < chunk.sectionCount; section++) {
                DataLayer layer = chunk.layer(section);
                if (layer == null) {
                    continue;
                }
                int baseY = (chunk.lowestSectionY + section) * 16;
                for (int y = 0; y < 16; y++) {
                    for (int z = 0; z < 16; z++) {
                        for (int x = 0; x < 16; x++) {
                            int light = layer.get(x, y, z);
                            if (light == 0) {
                                continue;
                            }
                            int worldX = chunk.x * 16 + x;
                            int worldY = baseY + y;
                            int worldZ = chunk.z * 16 + z;
                            if (worldY == ground.height(worldX, worldZ)) {
                                // Lit ground open to the sky reflects the light falling on it upward.
                                double reflectedLumens = (chunk.reflectance[x + z * 16] & 255) / 255.0 * illuminance(light);
                                lit.add(worldX + 0.5, worldY, worldZ + 0.5, reflectedLumens);
                                totalReflected += reflectedLumens;
                            }
                            if (light < SOURCE_LIGHT || !isSource(layer, x, y, z, light)) {
                                continue;
                            }
                            // A surface of emitting blocks (a lava pool) lights a flat run of equal cells; each cell
                            // counts for less, so a pool weighs like a few lamps rather than one per block.
                            double share = 1.0 / (1.0 + PLATEAU_WEIGHT * equalNeighbours(layer, x, y, z, light));
                            double brightness = light / 15.0;
                            double lumens = LAMP_LUMENS * brightness * brightness * share;
                            double open = openSky(ground, worldX + 0.5, worldY + 0.5, worldZ + 0.5);
                            double direct = lumens * (UPWARD_SHARE * open + ESCAPE_SHARE * (1.0 - open));
                            lamps.add(worldX + 0.5, worldY + 0.5, worldZ + 0.5, lumens, direct);
                            totalLumens += lumens;
                            totalDirect += direct;
                        }
                    }
                }
            }
        }
        double directShare = totalLumens > 0.0 ? totalDirect / totalLumens : DEFAULT_DIRECT_SHARE;
        double reflectedShare = totalLumens > 0.0 ? totalReflected / totalLumens : DEFAULT_REFLECTED_SHARE;
        return new Lights(lamps.column(0), lamps.column(1), lamps.column(2), lamps.column(3), lamps.column(4), lamps.size,
                lit.column(0), lit.column(1), lit.column(2), lit.column(3), lit.size, far, directShare, reflectedShare);
    }

    // Illuminance (lux) on a cell with the given block light, from a light-15 lamp of LAMP_LUMENS at the distance
    // the light level implies (it drops by one per block), by the inverse-square law.
    private static double illuminance(int light) {
        double distance = Math.max(15 - light, 0.7);
        return LAMP_LUMENS / (4.0 * Math.PI * distance * distance);
    }

    // Fraction of the sky a lamp sees: rays in equal solid-angle bands are blocked when they pass under the ground
    // height of a column they cross. Columns outside the loaded chunks count as open.
    private static double openSky(GroundHeights ground, double x, double y, double z) {
        int open = 0;
        int total = 0;
        for (double elevation : SKY_RAY_ELEVATIONS) {
            double rise = Math.tan(elevation);
            for (int a = 0; a < SKY_RAY_AZIMUTHS; a++) {
                double azimuth = 2.0 * Math.PI * (a + 0.5) / SKY_RAY_AZIMUTHS;
                double dx = Math.cos(azimuth);
                double dz = Math.sin(azimuth);
                boolean blocked = false;
                for (int t = 1; t <= SKY_RAY_REACH; t++) {
                    double height = y + t * rise;
                    if (height > ground.maxHeight) {
                        break;
                    }
                    if (ground.height((int) Math.floor(x + dx * t), (int) Math.floor(z + dz * t)) > height) {
                        blocked = true;
                        break;
                    }
                }
                total++;
                if (!blocked) {
                    open++;
                }
            }
        }
        return open / (double) total;
    }

    // Local maximum among the neighbours inside the same section.
    private static boolean isSource(DataLayer layer, int x, int y, int z, int light) {
        boolean edge = x == 0 || x == 15 || y == 0 || y == 15 || z == 0 || z == 15;
        if (edge && light < EDGE_SOURCE_LIGHT) {
            return false;
        }
        return (x == 0 || layer.get(x - 1, y, z) <= light)
                && (x == 15 || layer.get(x + 1, y, z) <= light)
                && (y == 0 || layer.get(x, y - 1, z) <= light)
                && (y == 15 || layer.get(x, y + 1, z) <= light)
                && (z == 0 || layer.get(x, y, z - 1) <= light)
                && (z == 15 || layer.get(x, y, z + 1) <= light);
    }

    private static int equalNeighbours(DataLayer layer, int x, int y, int z, int light) {
        return (x > 0 && layer.get(x - 1, y, z) == light ? 1 : 0)
                + (x < 15 && layer.get(x + 1, y, z) == light ? 1 : 0)
                + (y > 0 && layer.get(x, y - 1, z) == light ? 1 : 0)
                + (y < 15 && layer.get(x, y + 1, z) == light ? 1 : 0)
                + (z > 0 && layer.get(x, y, z - 1) == light ? 1 : 0)
                + (z < 15 && layer.get(x, y, z + 1) == light ? 1 : 0);
    }

    // Voxy's far light, re-read only after moving far or after a while; outside that it is reused, since
    // clustering already weighs it against the current position.
    private static VoxyFarField.Bins farField(LightSnapshot snapshot) {
        if (snapshot.voxyWorld == null) {
            farBins = VoxyFarField.Bins.NONE;
            farWorld = null;
            return farBins;
        }
        long now = System.nanoTime();
        boolean stale = snapshot.voxyWorld != farWorld
                || Double.isNaN(farFieldX)
                || Math.hypot(snapshot.eyeX - farFieldX, snapshot.eyeZ - farFieldZ) > FAR_FIELD_MOVE_BLOCKS
                || now - farFieldNanos > FAR_FIELD_MAX_AGE_NANOS;
        if (stale) {
            double loadedBlocks = (snapshot.radiusChunks + 0.5) * 16.0;
            farBins = VoxyFarField.measure(snapshot.voxyWorld, snapshot.eyeX, snapshot.eyeY, snapshot.eyeZ, loadedBlocks);
            farWorld = snapshot.voxyWorld;
            farFieldX = snapshot.eyeX;
            farFieldZ = snapshot.eyeZ;
            farFieldNanos = now;
        }
        return farBins;
    }

    private static void evaluate() {
        try {
            Eye current = eye;
            if (current != null) {
                Lights found = lights;
                latest = sky(found, current, visibleLamps);
                log(found);
            }
        } catch (RuntimeException e) {
            LOGGER.error("Faevon's Atmospherics: computing skyglow failed", e);
        } finally {
            EVALUATING.set(false);
        }
    }

    private static Sky sky(Lights found, Eye at, LongOpenHashSet visible) {
        // Nearby lamps, brightest at the eye first, each its own cluster; everything else goes into cells.
        Long2ObjectOpenHashMap<double[]> cells = new Long2ObjectOpenHashMap<>();
        int[] nearCandidates = new int[found.count()];
        double[] nearBrightness = new double[found.count()];
        int nearCandidateCount = 0;
        for (int i = 0; i < found.count(); i++) {
            double dx = found.x()[i] - at.x();
            double dy = found.y()[i] - at.y();
            double dz = found.z()[i] - at.z();
            double horizontal = Math.hypot(dx, dz);
            if (horizontal < NEAR_METRES) {
                nearCandidates[nearCandidateCount] = i;
                nearBrightness[nearCandidateCount] = found.lumens()[i] / Math.max(dx * dx + dy * dy + dz * dz, 1.0);
                nearCandidateCount++;
            } else {
                addToCell(cells, found.x()[i], found.y()[i], found.z()[i], found.direct()[i], 0.0, cellSize(horizontal));
            }
        }
        Integer[] byBrightness = new Integer[nearCandidateCount];
        for (int k = 0; k < nearCandidateCount; k++) {
            byBrightness[k] = k;
        }
        Arrays.sort(byBrightness, (a, b) -> Double.compare(nearBrightness[b], nearBrightness[a]));
        int nearCount = Math.min(nearCandidateCount, MAX_NEAR);
        int[] near = new int[nearCount];
        for (int k = 0; k < nearCandidateCount; k++) {
            int i = nearCandidates[byBrightness[k]];
            if (k < nearCount) {
                near[k] = i;
            } else {
                addToCell(cells, found.x()[i], found.y()[i], found.z()[i], found.direct()[i], 0.0, NEAR_CELL_METRES);
            }
        }
        for (int i = 0; i < found.groundCount(); i++) {
            double horizontal = Math.hypot(found.groundX()[i] - at.x(), found.groundZ()[i] - at.z());
            addToCell(cells, found.groundX()[i], found.groundY()[i], found.groundZ()[i], 0.0, found.reflected()[i],
                    horizontal < NEAR_METRES ? NEAR_CELL_METRES : cellSize(horizontal));
        }
        VoxyFarField.Bins bins = found.far();
        for (int i = 0; i < bins.count(); i++) {
            double horizontal = Math.hypot(bins.x()[i] - at.x(), bins.z()[i] - at.z());
            double lumens = bins.weight()[i] * LAMP_LUMENS;
            addToCell(cells, bins.x()[i], GROUND_LEVEL, bins.z()[i], lumens * found.directShare(), lumens * found.reflectedShare(), cellSize(horizontal));
        }

        // Skyglow sources: the nearby lamps and the cells; keep the MAX_CLUSTERS that matter most at the eye.
        int candidates = nearCount + cells.size();
        double[] xs = new double[candidates];
        double[] ys = new double[candidates];
        double[] zs = new double[candidates];
        double[] direct = new double[candidates];
        double[] reflected = new double[candidates];
        int n = 0;
        for (int k = 0; k < nearCount; k++) {
            int i = near[k];
            xs[n] = found.x()[i] - at.x();
            ys[n] = found.y()[i] - at.y();
            zs[n] = found.z()[i] - at.z();
            direct[n] = found.direct()[i];
            n++;
        }
        for (Long2ObjectMap.Entry<double[]> entry : cells.long2ObjectEntrySet()) {
            double[] cell = entry.getValue();
            double weight = cell[3] + cell[4];
            xs[n] = cell[0] / weight - at.x();
            ys[n] = cell[1] / weight - at.y();
            zs[n] = cell[2] / weight - at.z();
            direct[n] = cell[3];
            reflected[n] = cell[4];
            n++;
        }
        double[] importance = new double[n];
        Integer[] order = new Integer[n];
        for (int i = 0; i < n; i++) {
            // Skyglow from a source falls off roughly with distance to the power 1.5 over these ranges.
            importance[i] = (direct[i] + reflected[i]) / Math.pow(Math.max(Math.hypot(xs[i], zs[i]), 4.0), 1.5);
            order[i] = i;
        }
        Arrays.sort(order, (a, b) -> Double.compare(importance[b], importance[a]));
        int kept = Math.min(n, MAX_CLUSTERS);
        double[] kx = new double[kept];
        double[] ky = new double[kept];
        double[] kz = new double[kept];
        double[] kd = new double[kept];
        double[] kr = new double[kept];
        for (int k = 0; k < kept; k++) {
            int i = order[k];
            kx[k] = xs[i];
            ky[k] = ys[i];
            kz[k] = zs[i];
            kd[k] = direct[i];
            kr[k] = reflected[i];
        }
        float[] skyglow;
        boolean still = found == lastSkyglowLights
                && Math.abs(at.x() - lastSkyglowX) + Math.abs(at.y() - lastSkyglowY) + Math.abs(at.z() - lastSkyglowZ) < SKYGLOW_REUSE_METRES;
        if (still) {
            skyglow = lastSkyglow;
        } else {
            skyglow = new float[Skyglow.SIZE];
            Skyglow.compute(kx, ky, kz, kd, kr, kept, Math.max(at.y() - GROUND_LEVEL, 0.0), skyglow);
            lastSkyglow = skyglow;
            lastSkyglowLights = found;
            lastSkyglowX = at.x();
            lastSkyglowY = at.y();
            lastSkyglowZ = at.z();
        }

        // Glare sources: the nearby lamps, in world coordinates; lamps out of the eye's sight give none.
        Sky sky = new Sky(new long[nearCount], new double[nearCount], new double[nearCount], new double[nearCount], new double[nearCount], nearCount, skyglow);
        for (int k = 0; k < nearCount; k++) {
            int i = near[k];
            long key = BlockPos.asLong((int) Math.floor(found.x()[i]), (int) Math.floor(found.y()[i]), (int) Math.floor(found.z()[i]));
            sky.key()[k] = key;
            sky.x()[k] = found.x()[i];
            sky.y()[k] = found.y()[i];
            sky.z()[k] = found.z()[i];
            sky.lumens()[k] = visible.contains(key) ? found.lumens()[i] : 0.0;
        }
        return sky;
    }

    private static int cellSize(double horizontal) {
        return horizontal < FINE_CELL_LIMIT_METRES ? FINE_CELL_METRES : COARSE_CELL_METRES;
    }

    // Accumulates flux-weighted position and direct and reflected lumens in a world-aligned cell.
    private static void addToCell(Long2ObjectOpenHashMap<double[]> cells, double x, double y, double z, double direct, double reflected, int size) {
        double weight = direct + reflected;
        if (weight <= 0.0) {
            return;
        }
        long key = (long) size << 48 ^ (long) Math.floorDiv((int) Math.floor(x), size) << 24 ^ Math.floorDiv((int) Math.floor(z), size) & 0xFFFFFFL;
        double[] cell = cells.computeIfAbsent(key, k -> new double[5]);
        cell[0] += x * weight;
        cell[1] += y * weight;
        cell[2] += z * weight;
        cell[3] += direct;
        cell[4] += reflected;
    }

    // One line when the rounded values change, at most every few seconds, for tuning from latest.log.
    private static void log(Lights found) {
        double lamps = 0.0;
        double direct = 0.0;
        double reflected = 0.0;
        for (int i = 0; i < found.count(); i++) {
            lamps += found.lumens()[i];
            direct += found.direct()[i];
        }
        for (int i = 0; i < found.groundCount(); i++) {
            reflected += found.reflected()[i];
        }
        double farLumens = found.far().total() * LAMP_LUMENS;
        String rounded = String.format("%d %d %d", found.count() / 10, Math.round(Math.log10(1.0 + lamps) * 4), Math.round(Math.log10(1.0 + farLumens) * 4));
        long now = System.nanoTime();
        if (rounded.equals(lastLog) || now - lastLogNanos < LOG_INTERVAL_NANOS) {
            return;
        }
        lastLog = rounded;
        lastLogNanos = now;
        LOGGER.info("Faevon's Atmospherics: {} lamps ({} lm, {} lm straight up, {} lm reflected by lit ground); Voxy: {} sections, {} lit voxels ({} lm)",
                found.count(), Math.round(lamps), Math.round(direct), Math.round(reflected),
                found.far().sections(), found.far().litVoxels(), Math.round(farLumens));
    }

    // Ground heights across the snapshot's loaded chunks, decoded once per discovery.
    private static final class GroundHeights {
        private final LightSnapshot snapshot;
        private final int[][] decoded;
        final int maxHeight;

        GroundHeights(LightSnapshot snapshot) {
            this.snapshot = snapshot;
            this.decoded = new int[snapshot.totalChunks()][];
            this.maxHeight = snapshot.minY + (1 << snapshot.heightBits);
        }

        // First free block above the ground, or Integer.MIN_VALUE outside the loaded chunks.
        int height(int x, int z) {
            int slot = snapshot.slotOf(Math.floorDiv(x, 16), Math.floorDiv(z, 16));
            if (slot < 0) {
                return Integer.MIN_VALUE;
            }
            if (decoded[slot] == null) {
                SimpleBitStorage heights = snapshot.heights(slot);
                if (heights == null) {
                    return Integer.MIN_VALUE;
                }
                int[] columns = new int[256];
                for (int i = 0; i < 256; i++) {
                    columns[i] = heights.get(i) + snapshot.minY;
                }
                decoded[slot] = columns;
            }
            return decoded[slot][Math.floorMod(x, 16) + Math.floorMod(z, 16) * 16];
        }
    }

    // Column-wise growable double arrays.
    private static final class Growing {
        private final double[][] columns;
        int size;

        Growing(int width) {
            columns = new double[width][256];
        }

        void add(double... values) {
            if (size == columns[0].length) {
                for (int c = 0; c < columns.length; c++) {
                    columns[c] = Arrays.copyOf(columns[c], size * 2);
                }
            }
            for (int c = 0; c < columns.length; c++) {
                columns[c][size] = values[c];
            }
            size++;
        }

        double[] column(int c) {
            return columns[c];
        }
    }
}
