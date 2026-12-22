#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Signature hors ligne d'une version brouillon du client Windows (client-windows#6), par le
# porteur. La clé ne passe jamais par la CI.
# 1. télécharge les fichiers de la version brouillon ;
# 2. vérifie l'attestation de provenance GitHub de chaque paquet (gh 2.49 ou plus) ;
# 3. vérifie SHA256SUMS contre les fichiers téléchargés ;
# 4. compare le manifeste à une construction indépendante, faite avant par le porteur dans le
#    même système que la CI : sh scripts/build-container.sh <version> v<version> ;
# 5. signe SHA256SUMS (CMS détaché, ECDSA P-384, SHA-384), vérifie la signature et
#    l'empreinte du certificat, puis ajoute SHA256SUMS.p7s à la version, qui reste brouillon.
# Publication ensuite, après relecture : gh release edit <étiquette> --draft=false
#
# Usage : sh scripts/sign-release.sh <étiquette, ex. v0.0.1> <certificat.crt> <clé.key>
# Phrase de passe : demandée, ou lue selon SIGN_PASSIN (syntaxe -passin d'OpenSSL, ex. fd:3),
# pour la passer depuis le gestionnaire de mots de passe sans l'écrire sur disque.
set -eu

REPO=Cloison-OS/client-windows
[ $# -eq 3 ] || { echo "usage : sh scripts/sign-release.sh <vX.Y.Z> <certificat.crt> <clé.key>"; exit 2; }
TAG=$1 CRT=$2 KEY=$3
echo "$TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$' || { echo "ÉCHEC : étiquette $TAG"; exit 1; }
VERSION=${TAG#v}
FP=$(openssl x509 -in "$CRT" -outform DER | sha256sum | cut -c1-64)
PINNED=$(sed -n 's/^.*Empreinte du certificat de signature des versions : `\([0-9a-f]\{64\}\)`.*$/\1/p' README.md)
[ -n "$PINNED" ] || { echo "ÉCHEC : empreinte épinglée absente du README"; exit 1; }
[ "$FP" = "$PINNED" ] || { echo "ÉCHEC : certificat $FP différent de l'empreinte publiée $PINNED"; exit 1; }

gh attestation --help >/dev/null 2>&1 || { echo "ÉCHEC : gh 2.49 ou plus requis (gh attestation)"; exit 1; }
[ "$(gh release view "$TAG" --repo "$REPO" --json isDraft -q .isDraft)" = true ] ||
	{ echo "ÉCHEC : $TAG n'est pas une version brouillon"; exit 1; }

umask 077
DIR=$(pwd)/build/sign-$TAG
rm -rf "$DIR" && mkdir -p "$DIR"
gh release download "$TAG" --repo "$REPO" --dir "$DIR"
cd "$DIR"

echo "== Attestations de provenance"
for f in "CloisonOS-$VERSION.msi" "CloisonOS-$VERSION.zip" "CloisonOS-$VERSION-sources.tar.gz"; do
	gh attestation verify "$f" --repo "$REPO" --signer-workflow "$REPO/.github/workflows/release.yml" >/dev/null
	echo "   $f : attestation vérifiée"
done

echo "== Empreintes"
sha256sum -c SHA256SUMS

LOCAL=../../build-container/release/CloisonOS-$VERSION-MANIFEST.sha256
[ -f "$LOCAL" ] || { echo "ÉCHEC : construction indépendante absente (sh scripts/build-container.sh $VERSION $TAG)"; exit 1; }
echo "== Comparaison avec la construction indépendante"
diff -u "$LOCAL" "CloisonOS-$VERSION-MANIFEST.sha256"
cmp "../../build-container/release/CloisonOS-$VERSION.zip" "CloisonOS-$VERSION.zip"
echo "   fichiers livrés et .zip identiques à la construction indépendante"

echo "== Signature"
openssl cms -sign -binary -in SHA256SUMS -signer "$CRT" -inkey "$KEY" -md sha384 \
	${SIGN_PASSIN:+-passin "$SIGN_PASSIN"} -outform DER -out SHA256SUMS.p7s
openssl cms -verify -binary -inform DER -in SHA256SUMS.p7s -content SHA256SUMS \
	-certfile "$CRT" -CAfile "$CRT" -purpose any -out /dev/null
echo "   signature vérifiée, certificat $FP"

gh release upload "$TAG" SHA256SUMS.p7s --repo "$REPO"
echo "== SHA256SUMS.p7s ajouté à $TAG (toujours brouillon)."
echo "   Relire la version, puis : gh release edit $TAG --repo $REPO --draft=false"
