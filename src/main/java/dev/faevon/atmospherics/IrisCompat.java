package dev.faevon.atmospherics;

import net.fabricmc.loader.api.FabricLoader;
import net.irisshaders.iris.api.v0.IrisApi;

// With a shader pack active the pack owns the sky, and these shaders would write raw colour into the pack's
// buffers. The night sky then steps aside and leaves vanilla's star call to the pack.
final class IrisCompat {
    private static final boolean IRIS_LOADED = FabricLoader.getInstance().isModLoaded("iris");

    private IrisCompat() {
    }

    static boolean shaderPackInUse() {
        return IRIS_LOADED && Api.shaderPackInUse();
    }

    // Holds the only reference to Iris classes, so it is never loaded without Iris.
    private static final class Api {
        static boolean shaderPackInUse() {
            return IrisApi.getInstance().isShaderPackInUse();
        }
    }
}
