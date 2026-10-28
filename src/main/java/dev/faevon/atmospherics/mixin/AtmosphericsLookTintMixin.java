package dev.faevon.atmospherics.mixin;

import net.minecraft.client.renderer.LevelRenderer;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

// Atmospherics merges ambientfog$getTwilightLookTint into LevelRenderer and uses it to tint its whole horizon
// haze ring by how far the player looks toward the sun. Mixin only allows injecting into a merged method from a
// higher priority than the mixin that merged it (Atmospherics uses the default 1000). Applied only when
// Atmospherics is loaded; see MixinPlugin.
@Mixin(value = LevelRenderer.class, priority = 1500)
public abstract class AtmosphericsLookTintMixin {
    @Inject(method = "ambientfog$getTwilightLookTint", at = @At("HEAD"), cancellable = true)
    private static void faevons_atmospherics$ignoreViewDirection(CallbackInfoReturnable<Float> cir) {
        cir.setReturnValue(0.0F);
    }
}
