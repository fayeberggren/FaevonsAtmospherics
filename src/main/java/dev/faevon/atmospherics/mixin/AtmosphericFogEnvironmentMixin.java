package dev.faevon.atmospherics.mixin;

import com.llamalad7.mixinextras.injector.ModifyExpressionValue;
import net.minecraft.client.renderer.fog.environment.AtmosphericFogEnvironment;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;

@Mixin(AtmosphericFogEnvironment.class)
public abstract class AtmosphericFogEnvironmentMixin {
    // Vanilla blends the fog colour toward the sunrise colour by how far the camera faces the sun, so the
    // whole horizon changes colour as the player turns. The sunrise fan already colours the sun's side of
    // the sky, so the fog keeps its time-of-day colour regardless of view direction.
    @ModifyExpressionValue(method = "getBaseColor", at = @At(value = "INVOKE", target = "Lorg/joml/Vector3fc;dot(FFF)F"))
    private float faevons_atmospherics$ignoreViewDirection(float facingSun) {
        return 0.0F;
    }
}
