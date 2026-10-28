#!/bin/sh
# Builds the mod jar without Gradle: Minecraft 26.x ships unobfuscated, so no remapping is needed.
set -eu
cd "$(dirname "$0")"
LIB="${PANDORA_LIBRARIES:-$HOME/.local/share/PandoraLauncher/libraries}"
IRIS="${IRIS_JAR:?set IRIS_JAR to the Iris mod jar}"
VOXY="${VOXY_JAR:?set VOXY_JAR to the Voxy mod jar}"
CP="$LIB/net/minecraft/26.3/minecraft-client-26.3.jar:$LIB/net/fabricmc/sponge-mixin/0.17.5+mixin.0.8.7/sponge-mixin-0.17.5+mixin.0.8.7.jar:$LIB/net/fabricmc/fabric-loader/0.20.1/fabric-loader-0.20.1.jar:$LIB/org/ow2/asm/asm/9.10.1/asm-9.10.1.jar:$LIB/org/ow2/asm/asm-tree/9.10.1/asm-tree-9.10.1.jar:$LIB/org/joml/joml/1.10.8/joml-1.10.8.jar:$LIB/org/slf4j/slf4j-api/2.0.17/slf4j-api-2.0.17.jar:$LIB/org/jspecify/jspecify/1.0.0/jspecify-1.0.0.jar:$LIB/it/unimi/dsi/fastutil/8.5.18/fastutil-8.5.18.jar:$IRIS:$VOXY"
EXTRAS="$(mktemp -d)"
trap 'rm -rf "$EXTRAS" build/classes' EXIT
unzip -q -o -j "$LIB/net/fabricmc/fabric-loader/0.20.1/fabric-loader-0.20.1.jar" 'META-INF/jars/mixinextras-fabric-*.jar' -d "$EXTRAS"
VERSION="$(sed -n 's/.*"version": "\(.*\)".*/\1/p' src/main/resources/fabric.mod.json)"
rm -rf build && mkdir -p build/classes
javac --release 25 -proc:none -Xlint:all -cp "$CP:$(ls "$EXTRAS"/*.jar)" -d build/classes $(find src/main/java -name '*.java')
cp -r src/main/resources/. build/classes/
jar --create --file "build/faevons-atmospherics-$VERSION.jar" -C build/classes .
echo "build/faevons-atmospherics-$VERSION.jar"
