#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Compilation croisée (client-windows#1, #6) depuis WSL/Ubuntu ou la CI, avec MinGW-w64 :
# OpenSSL puis strongSwan pour Windows 64 bits. Sources épinglées et vérifiées (SHA-256).
# Résultat : build/dist/ (binaires et DLL). Prérequis (Ubuntu) : gcc-mingw-w64-x86-64
# binutils-mingw-w64-x86-64 mingw-w64-x86-64-dev autoconf automake libtool pkg-config gperf
# bison flex make perl.
#
# Construction reproductible : préfixes fixes (installation par DESTDIR), chemins de
# compilation retirés (-ffile-prefix-map), pas d'horodatage dans les en-têtes PE,
# SOURCE_DATE_EPOCH (date du dernier commit) pour OpenSSL.
#
# Usage : sh scripts/build-wsl.sh   (depuis la racine du dépôt)
set -eu

HOST=x86_64-w64-mingw32
OPENSSL_VER=3.5.10
OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
OPENSSL_URL=https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VER/openssl-$OPENSSL_VER.tar.gz
# strongSwan 6.2.0 : signature GPG vérifiée le 2026-12-21 avec la clé de publication
# 948F 158A 4E76 A27B F3D0 7532 DF42 C170 B34D BA77 ; seule l'empreinte SHA-256 est
# épinglée ici (le site ne publie que du MD5, exclu par l'ADR-0009).
SWAN_VER=6.2.0
SWAN_SHA256=d67e527b9d5c4293e5f018e58736e2617f51a2c1761665ca1b6ff34cf3a0421c
SWAN_URL=https://download.strongswan.org/strongswan-$SWAN_VER.tar.bz2
# Wintun 0.14.1 (carte virtuelle signée, DLL redistribuable sans modification avec un
# logiciel qui n'utilise que l'API de wintun.h) : empreinte publiée sur wintun.net.
WINTUN_VER=0.14.1
WINTUN_SHA256=07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51
WINTUN_URL=https://www.wintun.net/builds/wintun-$WINTUN_VER.zip
PATCHES=$(pwd)/patches/strongswan

ROOT=$(pwd)/build
DL=$ROOT/dl
SRC=$ROOT/src
STAGE=$ROOT/stage
# Préfixes compilés, identiques sur toute machine. Sous Windows, ces chemins ne sont jamais
# utilisés : la configuration est cherchée à côté de l'exécutable (0002-windows-safe-paths).
OSSL_PREFIX=/cloisonos/openssl
SWAN_PREFIX=/cloisonos/strongswan
OSSL=$STAGE$OSSL_PREFIX
DIST=$ROOT/dist
JOBS=$(nproc)
mkdir -p "$DL" "$SRC"

SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || echo 0)}
export SOURCE_DATE_EPOCH TZ=UTC LC_ALL=C
REPRO_CFLAGS="-ffile-prefix-map=$ROOT=/build -fdebug-prefix-map=$ROOT=/build"
REPRO_LDFLAGS="-Wl,--no-insert-timestamp"

fetch() { # url sha256
	f=$DL/$(basename "$1")
	if [ ! -f "$f" ]; then
		curl -fsSL -o "$f.part" "$1"
		mv "$f.part" "$f"
	fi
	if ! echo "$2  $f" | sha256sum -c --quiet -; then
		echo "ÉCHEC : empreinte de $f"
		rm -f "$f"
		exit 1
	fi
}

echo "== Sources"
fetch "$OPENSSL_URL" "$OPENSSL_SHA256"
fetch "$SWAN_URL" "$SWAN_SHA256"
fetch "$WINTUN_URL" "$WINTUN_SHA256"
rm -rf "$SRC/wintun" && unzip -q -o "$DL/wintun-$WINTUN_VER.zip" -d "$SRC"

# Sans chargement dynamique de code (no-dso, no-module, no-engine) : aucun module ni moteur
# ne peut être chargé depuis un fichier, quelle que soit la configuration.
# OpenSSL compile avec des chemins relatifs et inscrit ses options de compilation dans la
# bibliothèque : pas de -ffile-prefix-map ici, il y ferait figurer le chemin de compilation.
echo "== OpenSSL $OPENSSL_VER (MinGW-w64, DLL, sans chargement dynamique)"
if [ ! -f "$OSSL/lib/libcrypto.dll.a" ]; then
	rm -rf "$SRC/openssl-$OPENSSL_VER" "$STAGE$OSSL_PREFIX"
	tar -xzf "$DL/openssl-$OPENSSL_VER.tar.gz" -C "$SRC"
	(cd "$SRC/openssl-$OPENSSL_VER" &&
	 ./Configure mingw64 --cross-compile-prefix=$HOST- --prefix="$OSSL_PREFIX" --libdir=lib \
		shared no-docs no-tests no-dtls no-ssl3 no-zlib no-idea no-legacy \
		no-dso no-module no-engine $REPRO_LDFLAGS >/dev/null &&
	 make -j"$JOBS" >/dev/null && make install_sw DESTDIR="$STAGE" >/dev/null)
fi

echo "== strongSwan $SWAN_VER (IKEv2 seul, service Windows, ESP en espace utilisateur avec Wintun)"
rm -rf "$SRC/strongswan-$SWAN_VER" "$DIST" "$STAGE$SWAN_PREFIX"
tar -xjf "$DL/strongswan-$SWAN_VER.tar.bz2" -C "$SRC"
# Couche Wintun pour tun_device et correctifs Windows (client-windows#1, étape 1B) ;
# chemins de configuration sûrs sous Windows (0002, client-windows#6)
cp "$SRC/wintun/include/wintun.h" "$SRC/strongswan-$SWAN_VER/src/libstrongswan/networking/"
(cd "$PATCHES" && find src -type f -name '*.c' -exec cp {} "$SRC/strongswan-$SWAN_VER/{}" \;)
for p in "$PATCHES"/*.patch; do
	patch -s -p1 -d "$SRC/strongswan-$SWAN_VER" < "$p"
done
(cd "$SRC/strongswan-$SWAN_VER" &&
 CFLAGS="-O2 -mno-ms-bitfields $REPRO_CFLAGS" CPPFLAGS="-I$OSSL/include" \
 LDFLAGS="-L$OSSL/lib $REPRO_LDFLAGS" LIBS="-liphlpapi" \
 PKG_CONFIG_PATH="$OSSL/lib/pkgconfig" \
 ./configure --host=$HOST --prefix="$SWAN_PREFIX" \
	--disable-defaults --enable-ikev2 --enable-monolithic --enable-static --disable-shared \
	--enable-svc --enable-socket-win --enable-kernel-iph --enable-winhttp \
	--enable-libipsec --enable-kernel-libipsec \
	--enable-openssl --enable-drbg --enable-nonce \
	--enable-x509 --enable-constraints --enable-revocation --enable-pubkey \
	--enable-pem --enable-pkcs1 --enable-pkcs8 \
	--enable-vici --enable-swanctl --enable-pki >"$ROOT/configure.log" 2>&1 ||
	{ tail -30 "$ROOT/configure.log"; exit 1; }
 make -j"$JOBS" >"$ROOT/make.log" 2>&1 || { tail -40 "$ROOT/make.log"; exit 1; }
 make install DESTDIR="$STAGE" >/dev/null)

# Livrables : exécutables et DLL, à plat dans dist/bin.
mkdir -p "$DIST/bin"
cp "$STAGE$SWAN_PREFIX/bin/charon-svc.exe" "$STAGE$SWAN_PREFIX/sbin/swanctl.exe" \
	"$STAGE$SWAN_PREFIX/bin/pki.exe" "$DIST/bin/"
cp "$OSSL"/bin/libcrypto-*.dll "$DIST/bin/"
cp "$SRC/wintun/bin/amd64/wintun.dll" "$DIST/bin/"
$HOST-strip --strip-unneeded "$DIST"/bin/charon-svc.exe "$DIST"/bin/swanctl.exe \
	"$DIST"/bin/pki.exe "$DIST"/bin/libcrypto-*.dll

echo "== Résultat : $DIST"
find "$DIST" -type f \( -name '*.exe' -o -name '*.dll' \) -exec ls -l {} \; | awk '{print $5, $9}' | sed "s|$DIST/||"
