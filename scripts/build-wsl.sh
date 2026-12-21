#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Compilation croisée du prototype (lot 1, client-windows#1) depuis WSL/Ubuntu avec
# MinGW-w64 : OpenSSL puis strongSwan pour Windows 64 bits. Sources épinglées et
# vérifiées (SHA-256). Résultat : build/dist/ (binaires et DLL à copier sur la VM Windows
# de test). Prérequis (Ubuntu) : gcc-mingw-w64-x86-64 binutils-mingw-w64-x86-64
# mingw-w64-x86-64-dev autoconf automake libtool pkg-config gperf bison flex make perl.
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

ROOT=$(pwd)/build
DL=$ROOT/dl
SRC=$ROOT/src
OSSL=$ROOT/openssl
DIST=$ROOT/dist
JOBS=$(nproc)
mkdir -p "$DL" "$SRC"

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

echo "== OpenSSL $OPENSSL_VER (MinGW-w64, DLL)"
if [ ! -f "$OSSL/lib64/libcrypto.dll.a" ] && [ ! -f "$OSSL/lib/libcrypto.dll.a" ]; then
	rm -rf "$SRC/openssl-$OPENSSL_VER"
	tar -xzf "$DL/openssl-$OPENSSL_VER.tar.gz" -C "$SRC"
	(cd "$SRC/openssl-$OPENSSL_VER" &&
	 ./Configure mingw64 --cross-compile-prefix=$HOST- --prefix="$OSSL" --libdir=lib \
		shared no-docs no-tests no-dtls no-ssl3 no-zlib no-idea no-legacy >/dev/null &&
	 make -j"$JOBS" >/dev/null && make install_sw >/dev/null)
fi

echo "== strongSwan $SWAN_VER (IKEv2 seul, service Windows)"
rm -rf "$SRC/strongswan-$SWAN_VER" "$DIST"
tar -xjf "$DL/strongswan-$SWAN_VER.tar.bz2" -C "$SRC"
(cd "$SRC/strongswan-$SWAN_VER" &&
 CFLAGS="-O2 -mno-ms-bitfields" CPPFLAGS="-I$OSSL/include" LDFLAGS="-L$OSSL/lib" \
 PKG_CONFIG_PATH="$OSSL/lib/pkgconfig" \
 ./configure --host=$HOST --prefix="$DIST" \
	--disable-defaults --enable-ikev2 --enable-monolithic --enable-static --disable-shared \
	--enable-svc --enable-socket-win --enable-kernel-iph --enable-kernel-wfp --enable-winhttp \
	--enable-libipsec \
	--enable-openssl --enable-drbg --enable-nonce \
	--enable-x509 --enable-constraints --enable-revocation --enable-pubkey \
	--enable-pem --enable-pkcs1 --enable-pkcs8 \
	--enable-vici --enable-swanctl --enable-pki >"$ROOT/configure.log" 2>&1 ||
	{ tail -30 "$ROOT/configure.log"; exit 1; }
 make -j"$JOBS" >"$ROOT/make.log" 2>&1 || { tail -40 "$ROOT/make.log"; exit 1; }
 make install >/dev/null)
cp "$OSSL"/bin/libcrypto-*.dll "$DIST/bin/" 2>/dev/null || true

echo "== Résultat : $DIST"
find "$DIST" -type f \( -name '*.exe' -o -name '*.dll' \) -exec ls -l {} \; | awk '{print $5, $9}' | sed "s|$DIST/||"
