package dev.faevon.atmospherics;

// Artificial skyglow from Garstang's (1986) single-scattering model, evaluated on the worker thread for a grid of
// directions around the eye; the shaders interpolate the grid. Units: metres (one block), lumens, candela, cd/m^2.
//
// Light reaches the sky from each light cluster in two ways: light a lamp sends upward directly (spread evenly over
// the open sky it can see), and light reflected by lit ground (a Lambertian emitter). Along each line of sight that
// light is scattered toward the eye by air molecules (Rayleigh) and haze (aerosol), with real coefficients for 550 nm.
final class Skyglow {
    static final int AZIMUTHS = 48;
    // Altitude rows run from the horizon to the zenith, spaced as (row / (ROWS - 1))^2 * 90 degrees: dense near the
    // horizon, where skyglow changes fastest. The shader uses the same spacing.
    static final int ROWS = 8;
    static final int SIZE = AZIMUTHS * ROWS;

    // Scattering coefficients at ground level for 550 nm light and their scale heights: Rayleigh scattering by air,
    // and aerosol scattering for typical rural air with about 25 km visibility.
    private static final double RAYLEIGH_SCATTERING = 1.16e-5;
    private static final double RAYLEIGH_HEIGHT = 8000.0;
    private static final double AEROSOL_SCATTERING = 1.2e-4;
    private static final double AEROSOL_HEIGHT = 1500.0;
    private static final double AEROSOL_ASYMMETRY = 0.7;
    // The line of sight is integrated with log-spaced samples from NEAR to FAR metres.
    private static final int SAMPLES = 12;
    private static final double NEAR = 4.0;
    private static final double FAR = 30000.0;
    // A cluster's light comes from a lit area the size of a village, not a point: scattering closer than this to its
    // centre is evaluated at this distance, so the glow overhead stays even across a lit village instead of peaking
    // over each cluster.
    private static final double LAMP_NEAR = 80.0;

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
        spreadAroundHorizon(out);
    }

    // Light scattered more than once (which single scattering leaves out) and the spread of lit areas broaden a distant
    // town's light dome around the horizon: each row of the grid is smoothed in azimuth with this Gaussian width,
    // keeping its total light, so domes come out rounded rather than as columns.
    private static final double DOME_SPREAD_DEGREES = 25.0;

    private static void spreadAroundHorizon(float[] grid) {
        double sigma = DOME_SPREAD_DEGREES / (360.0 / AZIMUTHS);
        int reach = (int) Math.ceil(3.0 * sigma);
        double[] weights = new double[2 * reach + 1];
        double total = 0.0;
        for (int k = -reach; k <= reach; k++) {
            weights[k + reach] = Math.exp(-0.5 * k * k / (sigma * sigma));
            total += weights[k + reach];
        }
        float[] row = new float[AZIMUTHS];
        for (int r = 0; r < ROWS; r++) {
            System.arraycopy(grid, r * AZIMUTHS, row, 0, AZIMUTHS);
            for (int a = 0; a < AZIMUTHS; a++) {
                double sum = 0.0;
                for (int k = -reach; k <= reach; k++) {
                    sum += weights[k + reach] * row[Math.floorMod(a + k, AZIMUTHS)];
                }
                grid[a + r * AZIMUTHS] = (float) (sum / total);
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
