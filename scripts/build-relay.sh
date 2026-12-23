#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Compile le relais cloison-ikev2-tcpd (mode client) pour Windows depuis le dépôt helpers,
# à un commit épinglé (client-windows#6). Chaîne Rust figée par rust-toolchain.toml du crate.
# Construction reproductible : chemins retirés (--remap-path-prefix), Cargo.lock imposé.
# Prérequis : git, rustup, MinGW-w64. Résultat : build/dist/bin/cloison-ikev2-tcpd.exe
# Usage : sh scripts/build-relay.sh   (depuis la racine du dépôt)
set -eu

HELPERS_URL=https://github.com/Cloison-OS/helpers.git
# Commit de helpers dont le relais est livré (fusion de helpers#11, 2026-12-23 : source
# distincte, limites des sessions, Capsicum côté serveur, lecture tamponnée).
HELPERS_COMMIT=de27636bfe30036239e14abfbb1bd70d2a9e09ef
TARGET=x86_64-pc-windows-gnu

ROOT=$(pwd)/build
SRC=$ROOT/src/helpers
DIST=$ROOT/dist

if [ ! -d "$SRC/.git" ]; then
	rm -rf "$SRC"
	git clone -q --no-checkout "$HELPERS_URL" "$SRC"
fi
git -C "$SRC" fetch -q origin "$HELPERS_COMMIT"
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "$HELPERS_COMMIT"
[ "$(git -C "$SRC" rev-parse HEAD)" = "$HELPERS_COMMIT" ] || { echo "ÉCHEC : commit de helpers"; exit 1; }

CRATE=$SRC/cloison_ikev2_tcpd
CARGO_HOME=${CARGO_HOME:-$HOME/.cargo}
# Même date de référence que scripts/build-wsl.sh : celle du dernier commit de ce dépôt
# (horodatage des en-têtes PE posé par l'éditeur de liens).
SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}
export SOURCE_DATE_EPOCH
echo "== cloison-ikev2-tcpd ($HELPERS_COMMIT), $(cd "$CRATE" && rustc -V)"
(cd "$CRATE" &&
 RUSTFLAGS="--remap-path-prefix=$CRATE=/build/cloison_ikev2_tcpd --remap-path-prefix=$CARGO_HOME=/cargo --remap-path-prefix=$(rustc --print sysroot)=/rust" \
 cargo build -q --locked --release --target "$TARGET")
mkdir -p "$DIST/bin"
cp "$CRATE/target/$TARGET/release/cloison-ikev2-tcpd.exe" "$DIST/bin/"
ls -l "$DIST/bin/cloison-ikev2-tcpd.exe" | awk '{print $5, $9}'
