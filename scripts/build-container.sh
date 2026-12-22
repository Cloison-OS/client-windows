#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Construction indépendante d'une version, dans le même système que la CI (Ubuntu 24.04,
# image épinglée par empreinte), avec podman ou docker (client-windows#6). Sert au porteur à
# comparer, avant de signer, les fichiers livrés par la CI à sa propre construction : une
# construction WSL directe utilise d'autres versions de MinGW et de GCC, donc d'autres
# binaires. Le commit construit (HEAD par défaut, ou l'étiquette de la version) est cloné
# dans le conteneur ; sa date sert de SOURCE_DATE_EPOCH, comme en CI.
# Résultat : build-container/release/ (dont CloisonOS-<version>-MANIFEST.sha256).
# Usage : sh scripts/build-container.sh <version, ex. 0.0.1> [commit ou étiquette]
set -eu

# Même chemin de compilation que la CI : l'éditeur de liens MinGW trie la table des
# importations selon le chemin complet des bibliothèques (libcrypto sous /home/runner/...,
# avant les bibliothèques système sous /usr) ; un autre chemin changerait l'ordre des DLL.
W=/home/runner/work/client-windows/client-windows
IMAGE=docker.io/library/ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a
# Mêmes paquets que .github/workflows/release.yml, plus ce que l'image du runner fournit.
DEPS="gcc-mingw-w64-x86-64 binutils-mingw-w64-x86-64 mingw-w64-x86-64-dev autoconf automake
libtool pkg-config gperf bison flex make perl unzip wixl msitools git ca-certificates curl
python3 bzip2 xz-utils patch rustup"

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "usage : sh scripts/build-container.sh <version> [commit]"; exit 2; }
VERSION=$1
REF=$(git rev-parse --verify "${2:-HEAD}^{commit}")
ENGINE=$(command -v podman || command -v docker || true)
[ -n "$ENGINE" ] || { echo "ÉCHEC : podman ou docker requis"; exit 1; }
EPOCH=$(git log -1 --format=%ct "$REF")
OUT=$(pwd)/build-container
rm -rf "$OUT" && mkdir -p "$OUT"

"$ENGINE" run --rm --network=host \
	-v "$(pwd):/src:ro" -v "$OUT:/out" \
	-e SOURCE_DATE_EPOCH="$EPOCH" -e VERSION="$VERSION" -e DEPS="$DEPS" -e REF="$REF" -e W="$W" \
	"$IMAGE" sh -euc '
		export DEBIAN_FRONTEND=noninteractive
		apt-get update -qq >/dev/null
		apt-get install -y -qq --no-install-recommends $DEPS >/dev/null
		git config --global --add safe.directory "*"
		git clone -q /src "$W"
		cd "$W"
		git -c advice.detachedHead=false checkout -q "$REF"
		sh scripts/build-wsl.sh >/out/build.log 2>&1 || { tail -30 /out/build.log; exit 1; }
		sh scripts/build-relay.sh
		python3 -I scripts/package.py "$VERSION"
		dpkg-query -W gcc-mingw-w64-x86-64 binutils-mingw-w64-x86-64 wixl > /out/paquets.txt
		cp -r build/release /out/
	'
echo "== Résultat : $OUT/release (commit $REF)"
