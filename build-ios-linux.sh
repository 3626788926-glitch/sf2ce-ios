#!/bin/bash
# 在 Linux 上无 Xcode 交叉编译 iOS IPA（zig 工具链）
# 依赖：pip install ziglang==0.13.0
#       iOS SDK 放在 ./iPhoneOS15.6.sdk（theos/sdks 稀疏检出）
set -e
ZIG=${ZIG:-$(python3 -c "import ziglang,os;print(os.path.join(os.path.dirname(ziglang.__file__),'zig'))")}
SDK=${SDK:-$PWD/iPhoneOS15.6.sdk}
TARGET=aarch64-ios.11.0
CORE=core
OUT=build/ios
mkdir -p $OUT

if [ ! -f $CORE/libfba_ios.a ]; then
  [ -d $CORE ] || git clone --depth 1 https://github.com/libretro/fbalpha2012_cps1.git $CORE
  [ -f SF2CE/libretro.h ] || cp $CORE/src/burner/libretro/libretro.h SF2CE/libretro.h
  sed -i 's/defined(TARGET_OS_MAC)/0/' $CORE/src/dep/libs/zlib/zutil.h
  ( cd $CORE && make -f makefile.libretro platform=unix STATIC_LINKING=1 TARGET=libfba_ios.a \
      CC="$ZIG cc -target $TARGET -isystem $SDK/usr/include -Wno-nullability-completeness" \
      CXX="$ZIG c++ -target $TARGET -isystem $SDK/usr/include -Wno-nullability-completeness" \
      AR="$ZIG ar" -j8 )
fi

CFLAGS="-target $TARGET -isystem $SDK/usr/include -F$SDK/System/Library/Frameworks -fobjc-arc -ISF2CE"
for f in main AppDelegate GameViewController CoreBridge; do
  $ZIG cc $CFLAGS -x objective-c -c SF2CE/$f.mm -o $OUT/$f.o
done

$ZIG cc -target $TARGET -isysroot $SDK -L$SDK/usr/lib -F$SDK/System/Library/Frameworks \
  $OUT/main.o $OUT/AppDelegate.o $OUT/GameViewController.o $OUT/CoreBridge.o \
  $CORE/libfba_ios.a \
  -framework UIKit -framework Foundation -framework Metal -framework MetalKit \
  -framework AudioToolbox -framework QuartzCore -framework CoreGraphics \
  $SDK/usr/lib/libc++.tbd $SDK/usr/lib/libc++abi.tbd $SDK/usr/lib/libobjc.tbd \
  -o $OUT/SF2CE

rm -rf $OUT/Payload && mkdir -p $OUT/Payload/SF2CE.app
cp $OUT/SF2CE $OUT/Payload/SF2CE.app/
cp SF2CE/sf2ce.zip $OUT/Payload/SF2CE.app/
cp SF2CE/Info.dist.plist $OUT/Payload/SF2CE.app/Info.plist
printf 'APPL????' > $OUT/Payload/SF2CE.app/PkgInfo
( cd $OUT && zip -qry SF2CE.ipa Payload )
echo "OK -> $OUT/SF2CE.ipa"
