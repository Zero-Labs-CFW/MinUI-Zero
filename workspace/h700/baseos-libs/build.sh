#!/bin/sh
# The libraries BaseOS (pvaibhav/BaseOS) does not ship and the h700 payload needs, built lean from source in the tg5040
# toolchain (the one the h700 ELFs come from). MEASURED 2026-12-03 with readelf -d over the h700 ELFs and the cores:
# besides glibc, libz, libstdc++, libgcc_s and libasound (all in BaseOS v1.5.4's manifest/harvest.list), they need
# libSDL2, libSDL2_image, libSDL2_ttf (ours: ../sdl2_ttf) and, for picodrive only, libvorbisfile + libvorbis + libogg.
# No harfbuzz: our SDL2_ttf is built without it.
#   SDL2 2.28.5        audio = ALSA only, linked directly (NEEDED shows it, so the closure check below can see it);
#                      video = the dummy driver only. platform.c presents through fb0 or the DE layer itself and reads
#                      input from evdev directly; launch.sh sets SDL_VIDEODRIVER=dummy. No udev (SDL's no-udev joystick
#                      scan, only used with ZERO_SDL_JOYSTICK=1), no render, haptic, hidapi, sensor, power or GL.
#   SDL2_image 2.8.8   PNG (stb_image, and miniz for IMG_SavePNG) and BMP: the formats the frontend loads and saves.
#   libogg 1.3.5, libvorbis 1.3.7   libvorbis.so.0 + libvorbisfile.so.3 (picodrive's Sega CD audio tracks).
# Every library is checked to need nothing beyond the list BaseOS ships (or one of these) BEFORE it replaces the cache.
#   sh workspace/h700/baseos-libs/build.sh <cache dir>   -> <cache dir>/lib/*.so.N and <cache dir>/LICENSES/<name>/
set -e
CACHE=$1
[ -n "$CACHE" ] || { echo "usage: $0 <cache dir>"; exit 1; }
mkdir -p "$CACHE"
fetch() { # url sha256
	_t=$(basename "$1")
	if [ ! -f "$CACHE/$_t" ]; then
		curl -fsSL "$1" -o "$CACHE/$_t.part"
		mv "$CACHE/$_t.part" "$CACHE/$_t"
	fi
	[ "$(shasum -a 256 "$CACHE/$_t" | cut -d' ' -f1)" = "$2" ] || { echo "ERROR: $_t checksum"; exit 1; }
}
fetch https://github.com/libsdl-org/SDL/releases/download/release-2.28.5/SDL2-2.28.5.tar.gz \
	332cb37d0be20cb9541739c61f79bae5a477427d79ae85e352089afdaf6666e4
fetch https://github.com/libsdl-org/SDL_image/releases/download/release-2.8.8/SDL2_image-2.8.8.tar.gz \
	2213b56fdaff2220d0e38c8e420cbe1a83c87374190cba8c70af2156097ce30a
fetch https://downloads.xiph.org/releases/ogg/libogg-1.3.5.tar.gz \
	0eb4b4b9420a0f51db142ba3f9c64b333f826532dc0f48c6410ae51f4799b664
fetch https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz \
	0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab

docker run --rm --platform linux/amd64 -v "$CACHE:/w" tg5040-toolchain bash -ec '
CC=/opt/aarch64-linux-gnu/bin/aarch64-linux-gnu-gcc
T=${CC%gcc}
P=/tmp/prefix   # private install prefix: SDL2_image and libvorbis build against OUR SDL2 and libogg, not the sysroot copies
H="--host=aarch64-linux-gnu --prefix=$P --disable-static"
export CC CFLAGS="-O2 -mcpu=cortex-a53" PKG_CONFIG_PATH=$P/lib/pkgconfig PKG_CONFIG_LIBDIR=$P/lib/pkgconfig
step() { # name, then the configure arguments
	_n=$1; shift
	cd /tmp && tar xzf /w/$_n.tar.gz && cd $_n
	./configure $H "$@" >/tmp/$_n.cfg.log 2>&1 || { tail -30 /tmp/$_n.cfg.log; exit 1; }
	make -j8 >/tmp/$_n.make.log 2>&1 && make install >>/tmp/$_n.make.log 2>&1 || { tail -30 /tmp/$_n.make.log; exit 1; }
}
# The old ALSA API, MEASURED 2026-12-03 on the Plus (every game buzzed). The BaseOS libasound (1.2.6.1) is symbol-versioned
# and the one in this toolchain (1.1.4.1) is not, so a library linked here asks for plain snd_pcm_hw_params_set_rate_near and
# the device binds that to the oldest version, ALSA_0.9: the pre-2002 call that takes the rate by VALUE. SDL passes a
# pointer, the codec opened at its maximum (192000 Hz, period 4096) while SDL reported 48000, and everything played
# four times too fast into a buffer of 43 ms. The 65 calls that have an old version each have a __ alias that is the
# current one in both libraries, versioned or not, so SDL is compiled against those; the check below fails the build
# if any library still asks for a plain name.
ALSA_OLD="hw_params_get_access hw_params_get_format hw_params_get_subformat"
for _q in channels rate period_time period_size periods buffer_time buffer_size tick_time; do
	ALSA_OLD="$ALSA_OLD hw_params_get_$_q hw_params_get_${_q}_min hw_params_get_${_q}_max"
	ALSA_OLD="$ALSA_OLD hw_params_set_${_q}_near hw_params_set_${_q}_first hw_params_set_${_q}_last"
done
for _q in access format subformat; do ALSA_OLD="$ALSA_OLD hw_params_set_${_q}_first hw_params_set_${_q}_last"; done
for _q in avail_min silence_size silence_threshold sleep_min start_threshold stop_threshold tstamp_mode xfer_align; do
	ALSA_OLD="$ALSA_OLD sw_params_get_$_q"
done
ALSA_NEW=""; for _q in $ALSA_OLD; do ALSA_NEW="$ALSA_NEW -Dsnd_pcm_$_q=__snd_pcm_$_q"; done
CFLAGS="$CFLAGS $ALSA_NEW" step SDL2-2.28.5 --enable-video --enable-video-dummy --disable-video-x11 --disable-video-wayland --disable-video-kmsdrm \
	--disable-video-rpi --disable-video-vivante --disable-video-directfb --disable-video-offscreen --disable-video-opengl \
	--disable-video-opengles --disable-video-opengles1 --disable-video-opengles2 --disable-video-vulkan \
	--enable-alsa --disable-alsa-shared --disable-oss --disable-jack --disable-esd --disable-pipewire --disable-pulseaudio \
	--disable-arts --disable-nas --disable-sndio --disable-fusionsound --disable-diskaudio --disable-libsamplerate \
	--disable-render --disable-haptic --disable-hidapi --disable-sensor --disable-power --disable-locale --disable-misc \
	--disable-libudev --disable-dbus --disable-ime --disable-ibus --disable-fcitx --disable-joystick-virtual --disable-rpath
step SDL2_image-2.8.8 --with-sdl-prefix=$P --disable-sdltest --enable-stb-image --enable-png --enable-save-png --enable-bmp \
	--disable-avif --disable-gif --disable-jpg --disable-save-jpg --disable-jxl --disable-lbm --disable-pcx --disable-pnm \
	--disable-svg --disable-tga --disable-tif --disable-xcf --disable-xpm --disable-xv --disable-webp --disable-qoi
step libogg-1.3.5
step libvorbis-1.3.7 --with-ogg=$P --disable-docs --disable-examples --disable-oggtest

rm -rf /w/lib.part; mkdir -p /w/lib.part
for _l in libSDL2-2.0.so.0 libSDL2_image-2.0.so.0 libogg.so.0 libvorbis.so.0 libvorbisfile.so.3; do
	cp -L $P/lib/$_l /w/lib.part/$_l
	${T}strip --strip-unneeded /w/lib.part/$_l
done
# the closure: every NEEDED is a lib BaseOS v1.5.4 ships (manifest/harvest.list) or one of the libs built here
OK="libc|libm|libdl|libpthread|librt|libasound|libSDL2-2\.0|libogg|libvorbis"
for _l in /w/lib.part/*; do
	_bad=$(${T}readelf -d $_l | grep NEEDED | sed "s/.*\[\(.*\)\]/\1/" | grep -v -E "^($OK)\.so\.[0-9]+$" || true)
	[ -z "$_bad" ] || { rm -rf /w/lib.part; echo "ERROR: $(basename $_l) needs $_bad"; exit 1; }
done
# and none asks for an ALSA call by a name that has an old version (see ALSA_OLD above)
for _l in /w/lib.part/*; do
	_und=" $(${T}readelf --dyn-syms -W $_l | awk "\$7 == \"UND\" { sub(/@.*/, \"\", \$8); print \$8 }" | tr "\n" " ")"
	for _q in $ALSA_OLD; do
		case "$_und" in *" snd_pcm_$_q "*) rm -rf /w/lib.part; echo "ERROR: $(basename $_l) calls snd_pcm_$_q, which BaseOS binds to the old ALSA API"; exit 1 ;; esac
	done
done
rm -rf /w/lib; mv /w/lib.part /w/lib   # the cache only ever holds a set that passed the checks
'
# license texts, straight from the pinned tarballs
for _p in SDL2-2.28.5:LICENSE.txt:SDL2 SDL2_image-2.8.8:LICENSE.txt:SDL2_image libogg-1.3.5:COPYING:libogg libvorbis-1.3.7:COPYING:libvorbis; do
	_d=${_p%%:*}; _r=${_p#*:}; _f=${_r%%:*}; _n=${_r#*:}
	mkdir -p "$CACHE/LICENSES/$_n"
	tar xzf "$CACHE/$_d.tar.gz" -O "$_d/$_f" > "$CACHE/LICENSES/$_n/$_f"
done
echo "built $CACHE/lib: $(ls "$CACHE/lib" | tr '\n' ' ')"
