package dev.faevon.atmospherics;

import com.mojang.blaze3d.buffers.Std140Builder;
import it.unimi.dsi.fastutil.longs.Long2ObjectMap;
import it.unimi.dsi.fastutil.longs.Long2ObjectOpenHashMap;
import it.unimi.dsi.fastutil.objects.ObjectIterator;
import java.util.Arrays;

// Render-thread state for what the worker publishes each tick. Glare lamps are faded in and out by key, so a lamp
// coming into range or into sight changes the sky gradually, and their positions are written relative to the
// camera every frame. The skyglow grid is eased between ticks, so it follows the player without stepping.
final class ClusterFader {
    private static final float GLARE_FADE_SECONDS = 0.4F;
    private static final float SKYGLOW_EASE_SECONDS = 0.15F;
    // Lamps fainter than this are dropped once faded.
    private static final double MIN_LUMENS = 1.0;

    // x, y, z (world), current lumens, target lumens.
    private final Long2ObjectOpenHashMap<double[]> lamps = new Long2ObjectOpenHashMap<>();
    private final float[] skyglow = new float[Skyglow.SIZE];
    private LightPollution.Sky lastTarget;

    void update(LightPollution.Sky target, float seconds) {
        if (target != lastTarget) {
            lastTarget = target;
            for (double[] lamp : lamps.values()) {
                lamp[4] = 0.0;
            }
            for (int i = 0; i < target.count(); i++) {
                double[] lamp = lamps.computeIfAbsent(target.key()[i], k -> new double[5]);
                lamp[0] = target.x()[i];
                lamp[1] = target.y()[i];
                lamp[2] = target.z()[i];
                lamp[4] = target.lumens()[i];
            }
        }
        double rate = 1.0 - Math.exp(-seconds / GLARE_FADE_SECONDS);
        ObjectIterator<Long2ObjectMap.Entry<double[]>> entries = lamps.long2ObjectEntrySet().fastIterator();
        while (entries.hasNext()) {
            double[] lamp = entries.next().getValue();
            lamp[3] += (lamp[4] - lamp[3]) * rate;
            if (lamp[4] == 0.0 && lamp[3] < MIN_LUMENS) {
                entries.remove();
            }
        }
        float skyRate = 1.0F - (float) Math.exp(-seconds / SKYGLOW_EASE_SECONDS);
        for (int i = 0; i < Skyglow.SIZE; i++) {
            skyglow[i] += (target.skyglow()[i] - skyglow[i]) * skyRate;
        }
    }

    int glareCount() {
        return Math.min(lamps.size(), LightPollution.MAX_NEAR);
    }

    // Writes LightPollution.MAX_NEAR vec4s (position relative to the camera, lumens), the brightest at the camera
    // first; slots past glareCount() are zero.
    void writeGlare(Std140Builder builder, double cameraX, double cameraY, double cameraZ) {
        double[][] ordered = lamps.values().toArray(new double[0][]);
        double[] brightness = new double[ordered.length];
        Integer[] order = new Integer[ordered.length];
        for (int i = 0; i < ordered.length; i++) {
            double dx = ordered[i][0] - cameraX;
            double dy = ordered[i][1] - cameraY;
            double dz = ordered[i][2] - cameraZ;
            brightness[i] = ordered[i][3] / Math.max(dx * dx + dy * dy + dz * dz, 1.0);
            order[i] = i;
        }
        Arrays.sort(order, (a, b) -> Double.compare(brightness[b], brightness[a]));
        int count = glareCount();
        for (int k = 0; k < LightPollution.MAX_NEAR; k++) {
            if (k < count) {
                double[] lamp = ordered[order[k]];
                builder.putVec4((float) (lamp[0] - cameraX), (float) (lamp[1] - cameraY), (float) (lamp[2] - cameraZ), (float) lamp[3]);
            } else {
                builder.putVec4(0.0F, 0.0F, 0.0F, 0.0F);
            }
        }
    }

    // Writes the skyglow grid as Skyglow.SIZE / 4 vec4s.
    void writeSkyglow(Std140Builder builder) {
        for (int i = 0; i < Skyglow.SIZE; i += 4) {
            builder.putVec4(skyglow[i], skyglow[i + 1], skyglow[i + 2], skyglow[i + 3]);
        }
    }
}
