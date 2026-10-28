package dev.faevon.atmospherics;

import org.joml.Matrix3f;
import org.joml.Matrix4f;
import org.joml.Vector3f;

// The celestial frame is the one vanilla builds its stars in: it turns about +X by the star angle, the sun
// sits at +Y for sun angle 0, and -Y is overhead at midnight. Its poles lie on the horizon, -X to the north and +X
// to the south, so the sky turns as it does from Earth's equator, and at midnight +Z is due east.
final class SkyFrames {
    // The sky's seasons run on the world's clock. A year is twelve of Minecraft's 8-day lunar months, 96 days; over it
    // the stars on the meridian at midnight run once around the sky, about 15 minutes of right ascension each night,
    // so every part of the sky is seen at night in its season. The year starts on day 0 as a late-summer night, with
    // right ascension 20h on the meridian at midnight: the galactic core high in the evening, Cygnus overhead around
    // midnight and Andromeda climbing in the east toward dawn; Orion rules the nights half a year later.
    static final long YEAR_TICKS = 96L * 24000L;
    private static final double MIDNIGHT_RIGHT_ASCENSION_HOURS = 20.0;

    // Equatorial coordinates (J2000) to the celestial frame, and galactic coordinates (IAU 1958, as tabulated for
    // J2000) to the celestial frame. Columns are the source frame's axes.
    static final Matrix3f EQUATORIAL_TO_CELESTIAL;
    static final Matrix3f GALACTIC_TO_CELESTIAL;
    static final Matrix4f CELESTIAL_TO_GALACTIC;

    static {
        // The equator point on the meridian at midnight goes overhead (-Y), the point 6 hours east of it to the east
        // horizon (+Z) and the north celestial pole to the north horizon (-X).
        double meridian = Math.toRadians(MIDNIGHT_RIGHT_ASCENSION_HOURS * 15.0);
        Matrix3f celestialFromMeridian = new Matrix3f(
                new Vector3f(0.0F, -1.0F, 0.0F), new Vector3f(0.0F, 0.0F, 1.0F), new Vector3f(-1.0F, 0.0F, 0.0F));
        Matrix3f meridianFromEquatorial = new Matrix3f().rotationZ((float) -meridian);
        EQUATORIAL_TO_CELESTIAL = celestialFromMeridian.mul(meridianFromEquatorial);

        // The galactic centre lies at right ascension 266.405, declination -28.936 degrees; the north galactic pole
        // at 192.859, +27.128.
        Vector3f centre = equatorialDirection(266.40499, -28.93617);
        Vector3f northPole = equatorialDirection(192.85948, 27.12825);
        Vector3f quarter = new Vector3f(northPole).cross(centre).normalize();
        Matrix3f galacticToEquatorial = new Matrix3f(centre, quarter, northPole);
        GALACTIC_TO_CELESTIAL = new Matrix3f(EQUATORIAL_TO_CELESTIAL).mul(galacticToEquatorial);
        CELESTIAL_TO_GALACTIC = new Matrix4f(new Matrix3f(GALACTIC_TO_CELESTIAL).transpose());
    }

    private SkyFrames() {
    }

    // Unit vector for a right ascension and declination in degrees.
    static Vector3f equatorialDirection(double rightAscension, double declination) {
        double a = Math.toRadians(rightAscension);
        double d = Math.toRadians(declination);
        return new Vector3f((float) (Math.cos(d) * Math.cos(a)), (float) (Math.cos(d) * Math.sin(a)), (float) Math.sin(d));
    }

    // Matches SkyRenderer.renderSunMoonAndStars: rotate -90 degrees about Y, then by the body's angle about X.
    static Matrix4f celestialToWorld(float angleRadians, Matrix4f dest) {
        return dest.rotationY((float) (-Math.PI / 2.0)).rotateX(angleRadians);
    }

    // How far ahead of the sun the stars have turned at this point of the year, in radians: the stars gain one turn a
    // year on the sun, so each night they stand a little further west at the same hour.
    static float seasonAngle(long clockTicks) {
        return (float) (2.0 * Math.PI * Math.floorMod(clockTicks, YEAR_TICKS) / YEAR_TICKS);
    }

    // Direction of a body that vanilla draws at +Y of its own rotation (sun and moon).
    static Vector3f bodyDirection(float angleRadians, Vector3f dest) {
        return celestialToWorld(angleRadians, new Matrix4f()).transformDirection(dest.set(0.0F, 1.0F, 0.0F));
    }
}
