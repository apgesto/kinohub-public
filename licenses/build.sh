#!/usr/bin/env bash
# Сборка декодера звука FFmpeg для Media3 (T018, architecture §4.5) в локальный maven-репозиторий
# android/third_party/maven. Решение владельца 2026-12-11 (В2): готовый AAR лежит в git, CI его
# не пересобирает. Запускать на ПК при обновлении Media3 (версия ниже = libs.versions.toml media3).
#
#   tools/ffmpeg/build.sh            # нужны: git, JDK 21 (JAVA_HOME), ANDROID_HOME с NDK и CMake ниже
#
# Что собирается: модуль decoder_ffmpeg из исходников Media3 и FFmpeg без GPL (--enable-gpl
# не передаётся, сборка остаётся под LGPL-2.1+) и только с аудиодекодерами из DECODERS. ABI —
# armeabi-v7a и arm64-v8a (x86 из сценария Media3 вырезается из AAR). Страницы 16 КБ у arm64-v8a
# даёт NDK r28 (32-битный ARM остаётся на 4 КБ, так и должно быть):
# с ним выравнивание по умолчанию; проверка — tools/check-package.py на собранном пакете.
set -euo pipefail

MEDIA3_TAG=1.11.1
MEDIA3_COMMIT=8c6678b657ede1e7883fc164ef73ed483c7796c3
# README decoder_ffmpeg в Media3 1.11.1 рекомендует ветку release/6.0; берём её последний тег:
# FFmpeg разбирает чужие файлы, а точечные выпуски несут исправления декодеров.
FFMPEG_TAG=n6.0.1
FFMPEG_COMMIT=c41ff724ede7da657762d61097e26fac296c53bf
NDK_VERSION=28.2.13676358
CMAKE_VERSION=3.31.6
DECODERS=(ac3 eac3 dca mlp truehd)
# Не выше minSdk модуля Media3 (23), с которым линкуется JNI-обёртка (README decoder_ffmpeg):
# с 30 FFmpeg находит iconv из bionic (API 28+), а обёртка под API 23 его не видит.
API_LEVEL=23
ABIS=(armeabi-v7a arm64-v8a)

GROUP=io.github.inandrei.kinohub.thirdparty
ARTIFACT=media3-decoder-ffmpeg
VERSION=$MEDIA3_TAG-ffmpeg${FFMPEG_TAG#n}

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
REPO=$ROOT/android/third_party/maven
DEST=$REPO/${GROUP//.//}/$ARTIFACT/$VERSION
# Исходники и сборка — в постоянной папке: повторный запуск не клонирует заново.
WORK=${WORK:-${XDG_CACHE_HOME:-$HOME/.cache}/kinohub-ffmpeg}
mkdir -p "$WORK"
: "${ANDROID_HOME:?нужен ANDROID_HOME}"
NDK=$ANDROID_HOME/ndk/$NDK_VERSION
[[ -d $NDK ]] || { echo "нет NDK $NDK_VERSION: sdkmanager 'ndk;$NDK_VERSION'" >&2; exit 1; }
[[ -d $ANDROID_HOME/cmake/$CMAKE_VERSION ]] || { echo "нет CMake $CMAKE_VERSION: sdkmanager 'cmake;$CMAKE_VERSION'" >&2; exit 1; }

fetch() {  # fetch <url> <tag> <commit> <папка>
  [[ -d $4 ]] || git clone -q -c advice.detachedHead=false --depth 1 --branch "$2" "$1" "$4"
  local got; got=$(git -C "$4" rev-parse HEAD)
  [[ $got == "$3" ]] || { echo "$4: $got вместо $3" >&2; exit 1; }
}
echo "рабочая папка: $WORK"
fetch https://github.com/androidx/media.git "$MEDIA3_TAG" "$MEDIA3_COMMIT" "$WORK/media"
fetch https://github.com/FFmpeg/FFmpeg.git "$FFMPEG_TAG" "$FFMPEG_COMMIT" "$WORK/ffmpeg"

# GNU make есть в NDK: на ПК без make (контейнер разработки) берём его.
command -v make >/dev/null || export PATH=$NDK/prebuilt/linux-x86_64/bin:$PATH

MODULE=$WORK/media/libraries/decoder_ffmpeg
ln -sfn "$WORK/ffmpeg" "$MODULE/src/main/jni/ffmpeg"
# Сценарий Media3 без правок: собирает FFmpeg статически под четыре ABI.
(cd "$MODULE/src/main/jni" && ./build_ffmpeg.sh "$MODULE/src/main" "$NDK" linux-x86_64 "$API_LEVEL" "${DECODERS[@]}")

# NDK и CMake для JNI-обёртки — те же, что выше, а не версии AGP по умолчанию.
cat > "$WORK/pin.gradle" <<EOF
allprojects {
  plugins.withId("com.android.library") {
    android.ndkVersion = "$NDK_VERSION"
    android.externalNativeBuild.cmake.version = "$CMAKE_VERSION"
  }
}
EOF
(cd "$WORK/media" && ./gradlew --no-daemon -q -I "$WORK/pin.gradle" :lib-decoder-ffmpeg:assembleRelease)

AAR_IN=$MODULE/buildout/outputs/aar/lib-decoder-ffmpeg-release.aar
mkdir -p "$DEST"
AAR=$DEST/$ARTIFACT-$VERSION.aar
cp "$AAR_IN" "$AAR"
# Только наши ABI: x86 и x86_64 приложению не нужны (app/build.gradle.kts, abiFilters).
python3 - "$AAR" "${ABIS[@]}" <<'PY'
import os, sys, zipfile
src, keep = sys.argv[1], sys.argv[2:]
tmp = src + ".tmp"
with zipfile.ZipFile(src) as a, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as b:
    abis = set()
    for i in a.infolist():
        parts = i.filename.split("/")
        if parts[0] == "jni" and len(parts) == 3:
            if parts[1] not in keep:
                continue
            abis.add(parts[1])
        # Постоянная дата: повторная сборка из тех же исходников даёт тот же архив.
        i2 = zipfile.ZipInfo(i.filename, (1981, 1, 1, 1, 1, 2)); i2.external_attr = i.external_attr
        b.writestr(i2, a.read(i), zipfile.ZIP_DEFLATED)
assert abis == set(keep), f"в AAR ABI {sorted(abis)}, ожидалось {keep}"
os.replace(tmp, src)
PY

cat > "$DEST/$ARTIFACT-$VERSION.pom" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>$GROUP</groupId>
  <artifactId>$ARTIFACT</artifactId>
  <version>$VERSION</version>
  <packaging>aar</packaging>
  <description>androidx/media $MEDIA3_TAG decoder_ffmpeg, FFmpeg $FFMPEG_TAG ($FFMPEG_COMMIT), decoders: ${DECODERS[*]}, ABI: ${ABIS[*]}, NDK $NDK_VERSION. Built by tools/ffmpeg/build.sh.</description>
  <licenses>
    <license><name>Apache-2.0 (Media3)</name></license>
    <license><name>LGPL-2.1-or-later (FFmpeg)</name></license>
  </licenses>
  <dependencies>
    <dependency><groupId>androidx.media3</groupId><artifactId>media3-decoder</artifactId><version>$MEDIA3_TAG</version></dependency>
    <dependency><groupId>androidx.media3</groupId><artifactId>media3-exoplayer</artifactId><version>$MEDIA3_TAG</version><scope>runtime</scope></dependency>
  </dependencies>
</project>
EOF

# Уведомление LGPL в самом APK (assets/licenses, как OFL шрифтов в core/designsystem): версии,
# флаги сборки и где взять исходники. Ссылка для пользователя — экран «Установка» (В4).
NOTICE=$ROOT/android/feature-player/src/main/assets/licenses/FFmpeg-LGPL-2.1.txt
mkdir -p "$(dirname "$NOTICE")"
{
  cat <<NOTE
KinoHub includes FFmpeg (https://ffmpeg.org), licensed under the GNU Lesser General Public
License version 2.1 or later (full text below), linked into libffmpegJNI.so together with the
Apache-2.0 JNI wrapper of AndroidX Media3.

FFmpeg $FFMPEG_TAG, commit $FFMPEG_COMMIT
  source: https://github.com/FFmpeg/FFmpeg/tree/$FFMPEG_COMMIT
  configured by Media3 build_ffmpeg.sh, without --enable-gpl and --enable-nonfree;
  decoders: ${DECODERS[*]}; ABI: ${ABIS[*]}; Android NDK $NDK_VERSION, API level $API_LEVEL.
AndroidX Media3 decoder_ffmpeg $MEDIA3_TAG, commit $MEDIA3_COMMIT
  source: https://github.com/androidx/media/tree/$MEDIA3_COMMIT/libraries/decoder_ffmpeg
How to rebuild the library: https://apgesto.github.io/kinohub-public/licenses/

NOTE
  cat "$WORK/ffmpeg/COPYING.LGPLv2.1"
} > "$NOTICE"

(cd "$DEST" && sha256sum "$ARTIFACT-$VERSION.aar" "$ARTIFACT-$VERSION.pom" > SHA256SUMS)
echo "готово: $AAR ($(du -h "$AAR" | cut -f1))"
cat "$DEST/SHA256SUMS"
