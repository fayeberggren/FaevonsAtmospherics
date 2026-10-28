package dev.faevon.atmospherics;

import com.mojang.blaze3d.vertex.BufferBuilder;
import com.mojang.blaze3d.vertex.ByteBufferBuilder;
import com.mojang.blaze3d.vertex.DefaultVertexFormat;
import com.mojang.blaze3d.vertex.MeshData;
import com.mojang.renderpearl.api.pipeline.PrimitiveTopology;
import java.util.List;
import java.util.Random;
import org.joml.Vector3f;

// CPU-side geometry, built once on the worker thread. Nothing here touches the GPU; NightSkyRenderer uploads
// the vertex data to static buffers on the render thread and then closes these.
record SkyMeshes(Mesh stars, Mesh dome) implements AutoCloseable {
    // Brightest and faintest magnitudes the star mesh encodes. Sirius is -1.46. Open-cluster members go down to 12
    // for zoomed views; the general star field stops at FIELD_LIMIT, past which the sky shader's faint-star layers
    // take over.
    static final float MAG_MIN = -1.5F;
    static final float MAG_MAX = 12.0F;
    private static final float FIELD_LIMIT = 9.0F;
    // Real star counts: about 8400 stars to V 6.5 (the catalogue) and 117000 to V 9 over the whole sky, growing by
    // 10^0.458 per magnitude between.
    private static final int FIELD_STARS = 108_600;
    private static final double FIELD_COUNT_SLOPE = 0.458;
    // Cluster members are generated below the catalogue's limit or one and a half magnitudes below the cluster's total
    // light, whichever is fainter, with most of the cluster's light (the rest is in its catalogued bright stars); star
    // counts in clusters grow about 10^0.22 per magnitude, so a cluster shows a handful of bright members among many
    // faint ones.
    private static final double CLUSTER_COUNT_SLOPE = 0.22;
    private static final double CLUSTER_MEMBER_LIGHT = 0.7;
    private static final int MAX_CLUSTER_MEMBERS = 600;
    // Corners of generated field stars are scaled by this, which tells the star shader to dim them by the baked
    // galaxy's dust; catalogued stars and cluster members are observed brightnesses that include it already.
    static final float DUST_DIMMED_CORNER = 2.0F;
    private static final long SEED = 0x6E69676874736B79L;

    private static final float DOME_RADIUS = 100.0F;
    // Fine enough that the per-vertex sky physics (glare peaks near lamps) interpolates smoothly.
    private static final int DOME_SEGMENTS = 144;
    private static final int DOME_RINGS = 40;
    private static final float DOME_LOWEST_ALTITUDE = -12.0F;

    record Mesh(ByteBufferBuilder bytes, MeshData data) implements AutoCloseable {
        @Override
        public void close() {
            data.close();
            bytes.close();
        }
    }

    static SkyMeshes build() {
        return new SkyMeshes(buildStars(), buildDome());
    }

    @Override
    public void close() {
        stars.close();
        dome.close();
    }

    // Each star is a quad whose four vertices share the star's celestial direction; UV0 holds the corner and the
    // vertex shader expands it to a few pixels on screen. Colour alpha encodes the magnitude.
    private static Mesh buildStars() {
        Random random = new Random(SEED);
        List<SkyCatalogues.Star> catalogue = SkyCatalogues.brightStars();
        List<SkyCatalogues.DeepSkyObject> clusters = SkyCatalogues.deepSky().stream()
                .filter(object -> object.kind() == SkyCatalogues.Kind.OPEN_CLUSTER)
                .toList();
        int capacity = catalogue.size() + FIELD_STARS + clusters.size() * MAX_CLUSTER_MEMBERS;
        ByteBufferBuilder bytes = ByteBufferBuilder.exactlySized(DefaultVertexFormat.POSITION_TEX_COLOR.getVertexSize() * 4 * capacity);
        BufferBuilder builder = new BufferBuilder(bytes, PrimitiveTopology.QUADS, DefaultVertexFormat.POSITION_TEX_COLOR);
        Vector3f direction = new Vector3f();

        for (SkyCatalogues.Star star : catalogue) {
            SkyFrames.EQUATORIAL_TO_CELESTIAL.transform(SkyFrames.equatorialDirection(star.rightAscension(), star.declination()), direction);
            addStar(builder, direction, star.magnitude(), colorForIndex(star.colorIndex()), 1.0F);
        }

        Vector3f galactic = new Vector3f();
        double low = Math.pow(10.0, FIELD_COUNT_SLOPE * SkyCatalogues.BRIGHT_STAR_LIMIT);
        double high = Math.pow(10.0, FIELD_COUNT_SLOPE * FIELD_LIMIT);
        for (int i = 0; i < FIELD_STARS; i++) {
            float magnitude = (float) (Math.log10(low + random.nextDouble() * (high - low)) / FIELD_COUNT_SLOPE);
            randomDirection(random, magnitude, galactic);
            SkyFrames.GALACTIC_TO_CELESTIAL.transform(galactic, direction);
            addStar(builder, direction, magnitude, starColor(random), DUST_DIMMED_CORNER);
        }

        for (SkyCatalogues.DeepSkyObject cluster : clusters) {
            addClusterMembers(builder, random, cluster);
        }
        return new Mesh(bytes, builder.buildOrThrow());
    }

    private static void addStar(BufferBuilder builder, Vector3f celestial, float magnitude, int rgb, float corner) {
        int magnitudeCode = Math.round(Math.clamp((magnitude - MAG_MIN) / (MAG_MAX - MAG_MIN), 0.0F, 1.0F) * 255.0F);
        int color = magnitudeCode << 24 | rgb;
        builder.addVertex(celestial.x, celestial.y, celestial.z).setUv(-corner, -corner).setColor(color);
        builder.addVertex(celestial.x, celestial.y, celestial.z).setUv(corner, -corner).setColor(color);
        builder.addVertex(celestial.x, celestial.y, celestial.z).setUv(corner, corner).setColor(color);
        builder.addVertex(celestial.x, celestial.y, celestial.z).setUv(-corner, corner).setColor(color);
    }

    // An open cluster's fainter members, which the catalogue lacks: concentrated toward the centre (a Plummer profile
    // with half the light within a quarter of the catalogued diameter), out to three quarters of it.
    private static void addClusterMembers(BufferBuilder builder, Random random, SkyCatalogues.DeepSkyObject cluster) {
        Vector3f centre = new Vector3f();
        SkyFrames.EQUATORIAL_TO_CELESTIAL.transform(SkyFrames.equatorialDirection(cluster.rightAscension(), cluster.declination()), centre);
        Vector3f across = new Vector3f(centre).cross(Math.abs(centre.y) < 0.9F ? new Vector3f(0.0F, 1.0F, 0.0F) : new Vector3f(1.0F, 0.0F, 0.0F)).normalize();
        Vector3f up = new Vector3f(centre).cross(across);
        double scale = Math.toRadians(cluster.majorDiameter() / 60.0) / 4.0;
        double brightest = Math.max(SkyCatalogues.BRIGHT_STAR_LIMIT, cluster.magnitude() + 1.5);
        double remainingFlux = CLUSTER_MEMBER_LIGHT * Math.pow(10.0, -0.4 * cluster.magnitude());
        double low = Math.pow(10.0, CLUSTER_COUNT_SLOPE * brightest);
        double high = Math.pow(10.0, CLUSTER_COUNT_SLOPE * MAG_MAX);
        Vector3f direction = new Vector3f();
        for (int i = 0; i < MAX_CLUSTER_MEMBERS && remainingFlux > 0.0; i++) {
            float magnitude = (float) (Math.log10(low + random.nextDouble() * (high - low)) / CLUSTER_COUNT_SLOPE);
            remainingFlux -= Math.pow(10.0, -0.4 * magnitude);
            double radius = Math.min(scale / Math.sqrt(Math.pow(random.nextDouble(), -2.0 / 3.0) - 1.0), 3.0 * scale);
            double angle = random.nextDouble() * Math.PI * 2.0;
            direction.set(centre)
                    .fma((float) (radius * Math.cos(angle)), across)
                    .fma((float) (radius * Math.sin(angle)), up)
                    .normalize();
            addStar(builder, direction, magnitude, starColor(random), 1.0F);
        }
    }

    // Colour from the B-V index through the star's temperature (Ballesteros 2012).
    private static int colorForIndex(float colorIndex) {
        float kelvin = 4600.0F * (1.0F / (0.92F * colorIndex + 1.7F) + 1.0F / (0.92F * colorIndex + 0.62F));
        return whitened(blackbody(Math.clamp(kelvin, 2000.0F, 40000.0F)));
    }

    // Uniform on the sphere for bright stars; fainter stars crowd toward the galactic plane and its central
    // bulge, up to about 8 times the average density, so the Milky Way's band is also rich in resolved stars.
    private static void randomDirection(Random random, float magnitude, Vector3f dest) {
        float crowding = 5.0F * Math.clamp((magnitude - 3.0F) / 4.0F, 0.0F, 1.0F);
        float peak = 1.0F + crowding * 1.4F;
        while (true) {
            float z = random.nextFloat() * 2.0F - 1.0F;
            float angle = random.nextFloat() * (float) (Math.PI * 2.0);
            float ring = (float) Math.sqrt(1.0F - z * z);
            float longitude = angle > Math.PI ? angle - (float) (Math.PI * 2.0) : angle;
            float bulge = (float) Math.exp(-longitude * longitude / 0.5F);
            float planeDensity = (float) Math.exp(-(z * z) / (0.18F * 0.18F)) * (0.6F + 0.8F * bulge);
            if (random.nextFloat() * peak <= 1.0F + crowding * planeDensity) {
                dest.set(ring * (float) Math.cos(angle), ring * (float) Math.sin(angle), z);
                return;
            }
        }
    }

    // Spectral mix of stars around the naked-eye limit, which over-represents luminous hot stars and orange giants
    // compared with all stars. Colours are blackbody approximations pulled 30% toward white, since stars look much whiter than
    // their blackbody sRGB values; the shader further desaturates faint stars, as night vision does.
    private static int starColor(Random random) {
        float pick = random.nextFloat();
        float kelvin;
        if (pick < 0.18F) {
            kelvin = 10000.0F + random.nextFloat() * 15000.0F;
        } else if (pick < 0.40F) {
            kelvin = 7500.0F + random.nextFloat() * 2500.0F;
        } else if (pick < 0.57F) {
            kelvin = 6000.0F + random.nextFloat() * 1500.0F;
        } else if (pick < 0.70F) {
            kelvin = 5200.0F + random.nextFloat() * 800.0F;
        } else if (pick < 0.94F) {
            kelvin = 3900.0F + random.nextFloat() * 1300.0F;
        } else {
            kelvin = 2600.0F + random.nextFloat() * 1300.0F;
        }
        return whitened(blackbody(kelvin));
    }

    // Packs a blackbody colour pulled 30% toward white as 0xRRGGBB.
    private static int whitened(float[] rgb) {
        float max = Math.max(rgb[0], Math.max(rgb[1], rgb[2]));
        int color = 0;
        for (int channel = 0; channel < 3; channel++) {
            float value = 0.7F * rgb[channel] / max + 0.3F;
            color = color << 8 | Math.round(Math.clamp(value, 0.0F, 1.0F) * 255.0F);
        }
        return color;
    }

    // Tanner Helland's fit of blackbody colour to sRGB, 1000 K to 40000 K.
    private static float[] blackbody(float kelvin) {
        double t = kelvin / 100.0;
        double r = t <= 66.0 ? 255.0 : 329.698727446 * Math.pow(t - 60.0, -0.1332047592);
        double g = t <= 66.0 ? 99.4708025861 * Math.log(t) - 161.1195681661 : 288.1221695283 * Math.pow(t - 60.0, -0.0755148492);
        double b = t >= 66.0 ? 255.0 : t <= 19.0 ? 0.0 : 138.5177312231 * Math.log(t - 10.0) - 305.0447927307;
        return new float[] {
                (float) Math.clamp(r / 255.0, 0.0, 1.0),
                (float) Math.clamp(g / 255.0, 0.0, 1.0),
                (float) Math.clamp(b / 255.0, 0.0, 1.0)
        };
    }

    // World-space hemisphere (plus a margin below the horizon) that the fragment shader paints per pixel.
    private static Mesh buildDome() {
        ByteBufferBuilder bytes = ByteBufferBuilder.exactlySized(DefaultVertexFormat.POSITION.getVertexSize() * 6 * DOME_SEGMENTS * DOME_RINGS);
        BufferBuilder builder = new BufferBuilder(bytes, PrimitiveTopology.TRIANGLES, DefaultVertexFormat.POSITION);
        for (int ring = 0; ring < DOME_RINGS; ring++) {
            float lower = ringAltitude(ring);
            float upper = ringAltitude(ring + 1);
            for (int segment = 0; segment < DOME_SEGMENTS; segment++) {
                float left = (float) (Math.PI * 2.0 * segment / DOME_SEGMENTS);
                float right = (float) (Math.PI * 2.0 * (segment + 1) / DOME_SEGMENTS);
                domeVertex(builder, lower, left);
                domeVertex(builder, upper, left);
                domeVertex(builder, upper, right);
                domeVertex(builder, lower, left);
                domeVertex(builder, upper, right);
                domeVertex(builder, lower, right);
            }
        }
        return new Mesh(bytes, builder.buildOrThrow());
    }

    private static float ringAltitude(int ring) {
        return (float) Math.toRadians(DOME_LOWEST_ALTITUDE + (90.0F - DOME_LOWEST_ALTITUDE) * ring / DOME_RINGS);
    }

    private static void domeVertex(BufferBuilder builder, float altitude, float azimuth) {
        float horizontal = (float) Math.cos(altitude) * DOME_RADIUS;
        builder.addVertex(horizontal * (float) Math.cos(azimuth), (float) Math.sin(altitude) * DOME_RADIUS, horizontal * (float) Math.sin(azimuth));
    }
}
