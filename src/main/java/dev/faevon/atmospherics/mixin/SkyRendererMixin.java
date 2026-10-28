package dev.faevon.atmospherics.mixin;

import com.llamalad7.mixinextras.injector.wrapoperation.Operation;
import com.llamalad7.mixinextras.injector.wrapoperation.WrapOperation;
import com.llamalad7.mixinextras.sugar.Local;
import com.mojang.blaze3d.vertex.PoseStack;
import com.mojang.renderpearl.api.buffers.GpuBufferSlice;
import com.mojang.renderpearl.api.commands.RenderPass;
import dev.faevon.atmospherics.NightSkyRenderer;
import net.minecraft.client.renderer.SkyRenderer;
import net.minecraft.client.renderer.state.level.SkyRenderState;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(SkyRenderer.class)
public abstract class SkyRendererMixin {
    // Uniforms are written before render() opens its pass, so no buffer write happens inside the pass.
    @Inject(method = "render", at = @At("HEAD"))
    private void faevons_atmospherics$prepare(GpuBufferSlice fog, SkyRenderState state, CallbackInfo ci) {
        NightSkyRenderer.prepare(state);
    }

    // Drawn in the sky pass after the sky colour and sunrise fan, before the sun and moon. Everything is
    // additive, so the order relative to the sun and moon does not change the result.
    @Inject(
            method = "render",
            at = @At(
                    value = "INVOKE",
                    target = "Lnet/minecraft/client/renderer/SkyRenderer;renderSunriseAndSunset(Lcom/mojang/renderpearl/api/commands/RenderPass;Lcom/mojang/blaze3d/vertex/PoseStack;FLorg/joml/Vector4fc;)V",
                    shift = At.Shift.AFTER))
    private void faevons_atmospherics$draw(GpuBufferSlice fog, SkyRenderState state, CallbackInfo ci, @Local RenderPass pass) {
        NightSkyRenderer.draw(pass);
    }

    // The vanilla star call is also where Atmospherics draws its coloured, extra and resized stars, so skipping
    // it removes both star fields at once without touching Atmospherics' config.
    @WrapOperation(
            method = "renderSunMoonAndStars",
            at = @At(
                    value = "INVOKE",
                    target = "Lnet/minecraft/client/renderer/SkyRenderer;renderStars(Lcom/mojang/renderpearl/api/commands/RenderPass;FLcom/mojang/blaze3d/vertex/PoseStack;)V"))
    private void faevons_atmospherics$replaceStars(SkyRenderer renderer, RenderPass pass, float brightness, PoseStack poseStack, Operation<Void> original) {
        if (!NightSkyRenderer.ownsSky()) {
            original.call(renderer, pass, brightness, poseStack);
        }
    }
}
