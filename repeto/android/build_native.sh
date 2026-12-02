#!/bin/sh
# Zig ile Android için libmain.so (uygulama + LVGL + SQLite) ve libSDL3.so
# derler, Gradle projesinin jniLibs klasörüne (android/app/libs/<abi>) kopyalar.
#
# Kullanım: android/build_native.sh [abi...]   (varsayılan: arm64-v8a; x86_64 de verilebilir)
# Ortam:    ANDROID_NDK_HOME (varsayılan ~/Android/Sdk/ndk/28.2.13676358)
#           OPT (varsayılan ReleaseSmall)
set -eu
NDK=${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/28.2.13676358}
API=24
SR=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot
cd "$(dirname "$0")/.."
ABIS=${*:-arm64-v8a}
for ABI in $ABIS; do
    case $ABI in
        arm64-v8a) T=aarch64-linux-android ;;
        x86_64) T=x86_64-linux-android ;;
        *) echo "bilinmeyen ABI: $ABI"; exit 1 ;;
    esac
    OUT=zig-out/android/$ABI
    echo "== $ABI"
    zig build -Dtarget="$T.$API" -Doptimize="${OPT:-ReleaseSmall}" -Dndk="$NDK" --prefix "$OUT"
    mkdir -p "android/app/libs/$ABI"
    cp "$OUT/lib/libmain.so" "$OUT/lib/libSDL3.so" "android/app/libs/$ABI/"
done
