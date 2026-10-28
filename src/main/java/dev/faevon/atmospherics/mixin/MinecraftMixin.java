package dev.faevon.atmospherics.mixin;

import dev.faevon.atmospherics.LightPollution;
import net.minecraft.client.Minecraft;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(Minecraft.class)
public abstract class MinecraftMixin {
    @Inject(method = "tick", at = @At("TAIL"))
    private void faevons_atmospherics$sampleLightPollution(CallbackInfo ci) {
        LightPollution.tick((Minecraft) (Object) this);
    }
}
