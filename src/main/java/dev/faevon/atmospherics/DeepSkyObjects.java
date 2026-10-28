package dev.faevon.atmospherics;

import com.mojang.blaze3d.buffers.Std140Builder;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.List;
import org.joml.Vector3f;

// The deep-sky catalogue as the uniform block deep_sky.vsh reads: four vec4 per object, giving its centre and kind,
// its major and minor axes across the sky with their half-lengths, and its total light, bulge fraction, flags and a
// seed. The shaders draw one quad per object from the vertex index alone, so no vertex buffer is needed.
final class DeepSkyObjects {
    static final List<SkyCatalogues.DeepSkyObject> OBJECTS = SkyCatalogues.deepSky();
    static final int COUNT = OBJECTS.size();
    // Magnitude of one square degree of the natural zenith sky (21.9 mag/arcsec^2): total light is stored in units of
    // the natural sky's luminance times square degrees.
    private static final double NATURAL_SKY_SQUARE_DEGREE_MAGNITUDE = 21.9 - 2.5 * Math.log10(3600.0 * 3600.0);
    private static final double GOLDEN_RATIO_CONJUGATE = 0.6180339887;

    private DeepSkyObjects() {
    }

    static ByteBuffer uniformData() {
        Std140Builder builder = Std140Builder.intoBuffer(ByteBuffer.allocateDirect(COUNT * 64).order(ByteOrder.nativeOrder()));
        Vector3f centre = new Vector3f();
        Vector3f major = new Vector3f();
        Vector3f minor = new Vector3f();
        for (int i = 0; i < COUNT; i++) {
            SkyCatalogues.DeepSkyObject object = OBJECTS.get(i);
            double ra = Math.toRadians(object.rightAscension());
            double dec = Math.toRadians(object.declination());
            // North and east across the sky at the object, in equatorial coordinates; the position angle turns the major
            // axis from north toward east.
            Vector3f north = new Vector3f((float) (-Math.sin(dec) * Math.cos(ra)), (float) (-Math.sin(dec) * Math.sin(ra)), (float) Math.cos(dec));
            Vector3f east = new Vector3f((float) -Math.sin(ra), (float) Math.cos(ra), 0.0F);
            double angle = Math.toRadians(object.positionAngle());
            Vector3f majorEquatorial = new Vector3f(north).mul((float) Math.cos(angle)).fma((float) Math.sin(angle), east);
            Vector3f minorEquatorial = new Vector3f(north).mul((float) -Math.sin(angle)).fma((float) Math.cos(angle), east);
            SkyFrames.EQUATORIAL_TO_CELESTIAL.transform(SkyFrames.equatorialDirection(object.rightAscension(), object.declination()), centre);
            SkyFrames.EQUATORIAL_TO_CELESTIAL.transform(majorEquatorial, major);
            SkyFrames.EQUATORIAL_TO_CELESTIAL.transform(minorEquatorial, minor);
            float semiMajor = (float) Math.toRadians(object.majorDiameter() / 120.0);
            float semiMinor = (float) Math.toRadians(object.minorDiameter() / 120.0);
            float light = (float) Math.pow(10.0, -0.4 * (object.magnitude() - NATURAL_SKY_SQUARE_DEGREE_MAGNITUDE));
            float seed = (float) ((i * GOLDEN_RATIO_CONJUGATE) % 1.0 * 100.0);
            builder.putVec4(centre.x, centre.y, centre.z, object.kind().ordinal())
                    .putVec4(major.x, major.y, major.z, semiMajor)
                    .putVec4(minor.x, minor.y, minor.z, semiMinor)
                    .putVec4(light, object.bulgeFraction(), object.dustLane() ? 1.0F : 0.0F, seed);
        }
        return builder.get();
    }
}
