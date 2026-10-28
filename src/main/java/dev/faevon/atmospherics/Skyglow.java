package dev.faevon.atmospherics;

// Artificial skyglow from Garstang's (1986) single-scattering model, evaluated on the worker thread for a grid of
// directions around the eye; the shaders interpolate the grid. Units: metres (one block), lumens, candela, cd/m^2.
//
// Light reaches the sky from each light cluster in two ways: light a lamp sends upward directly (spread evenly over
// the open sky it can see), and light reflected by lit ground (a Lambertian emitter). Along each line of sight that
// light is scattered toward the eye by air molecules (Rayleigh) and haze (aerosol), with real coefficients for 550 nm.
final class Skyglow {
    static final int AZIMUTHS = 16;
    // Altitude rows run from the horizon to the zenith, spaced as (row / (ROWS - 1))^2 * 90 degrees: dense near the
    // horizon, where skyglow changes fastest. The shader uses the same spacing.
    static final int ROWS = 8;
    static final int SIZE = AZIMUTHS * ROWS;

    // Scattering coefficients at ground level for 550 nm light and their scale heights: Rayleigh scattering by air,
    // and aerosol scattering for clear air with about 40 km visibility.
    private static final double RAYLEIGH_SCATTERING = 1.16e-5;
    private static final double RAYLEIGH_HEIGHT = 8000.0;
    private static final double AEROSOL_SCATTERING = 7.8e-5;
    private static final double AEROSOL_HEIGHT = 1200.0;
    private static final double AEROSOL_ASYMMETRY = 0.7;
    // The line of sight is integrated with log-spaced samples from NEAR to FAR metres.
    private static final int SAMPLES = 12;
    private static final double NEAR = 4.0;
    private static final double FAR = 30000.0;
    // A lit area spreads its light over metres; scattering closer than this to a cluster's centre is evaluated at
    // this distance, so a line of sight passing a lamp does not spike into a point.
    private static final double LAMP_NEAR = 10.0;

    private Skyglow() {
    }

    static double rowAltitudeDegrees(int row) {
        double t = row / (double) (ROWS - 1);
        return 90.0 * t * t;
    }

    // Clusters relative to the eye: x, y, z, direct upward lumens, reflected lumens. Writes cd/m^2 for each grid
    // direction into `out`, indexed azimuth + row * AZIMUTHS (azimuth 0 along +x, increasing toward +z).
    static void compute(double[] x, double[] y, double[] z, double[] direct, double[] reflected, int count, double eyeAltitude, float[] out) {
        double ratio = Math.pow(FAR / NEAR, 1.0 / (SAMPLES - 1));
        double logRatio = Math.log(ratio);
        for (int row = 0; row < ROWS; row++) {
            double altitude = Math.toRadians(Math.max(rowAltitudeDegrees(row), 0.1));
            for (int a = 0; a < AZIMUTHS; a++) {
                double azimuth = 2.0 * Math.PI * a / AZIMUTHS;
                double vx = Math.cos(altitude) * Math.cos(azimuth);
                double vy = Math.sin(altitude);
                double vz = Math.cos(altitude) * Math.sin(azimuth);
                double luminance = 0.0;
                double distance = NEAR;
                for (int i = 0; i < SAMPLES; i++) {
                    double px = vx * distance;
                    double py = vy * distance;
                    double pz = vz * distance;
                    double height = Math.max(eyeAltitude + py, 0.0);
                    double rayleigh = RAYLEIGH_SCATTERING * Math.exp(-height / RAYLEIGH_HEIGHT);
                    double aerosol = AEROSOL_SCATTERING * Math.exp(-height / AEROSOL_HEIGHT);
                    double stepLength = distance * logRatio;
                    for (int c = 0; c < count; c++) {
                        double fx = px - x[c];
                        double fy = py - y[c];
                        double fz = pz - z[c];
                        double range = Math.max(Math.sqrt(fx * fx + fy * fy + fz * fz), LAMP_NEAR);
                        double cosPsi = fy / range;
                        if (cosPsi <= 0.0) {
                            continue;
                        }
                        // Direct light spread evenly over the upper hemisphere, reflected light Lambertian.
                        double intensity = direct[c] / (2.0 * Math.PI) + reflected[c] * cosPsi / Math.PI;
                        double cosTheta = -(fx * vx + fy * vy + fz * vz) / range;
                        double transmission = Math.exp(-(RAYLEIGH_SCATTERING + AEROSOL_SCATTERING) * 0.5 * (range + distance));
                        luminance += intensity / (range * range)
                                * (rayleigh * rayleighPhase(cosTheta) + aerosol * aerosolPhase(cosTheta))
                                * transmission * stepLength;
                    }
                    distance *= ratio;
                }
                out[a + row * AZIMUTHS] = (float) luminance;
            }
        }
    }

    private static double rayleighPhase(double cosTheta) {
        return 3.0 / (16.0 * Math.PI) * (1.0 + cosTheta * cosTheta);
    }

    private static double aerosolPhase(double cosTheta) {
        double g = AEROSOL_ASYMMETRY;
        return (1.0 - g * g) / (4.0 * Math.PI * Math.pow(1.0 + g * g - 2.0 * g * cosTheta, 1.5));
    }
}
