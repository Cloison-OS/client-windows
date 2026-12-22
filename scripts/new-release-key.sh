#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Crée la clé et le certificat de signature des versions du client Windows (ADR-0033,
# client-windows#6). À lancer UNE fois par le porteur, hors ligne si possible.
# - Clé ECDSA P-384, chiffrée AES-256 par une phrase de passe (demandée deux fois) ;
#   à ranger dans KeePass, jamais dans un dépôt ni dans la CI.
# - Certificat auto-signé, SHA-384, 5 ans, usage signature seulement : public.
# - Affiche l'empreinte SHA-256 du certificat, à publier sur plusieurs canaux (README du
#   dépôt, site, documentation) : c'est elle que la vérification épingle.
# Usage : sh scripts/new-release-key.sh <dossier de sortie, hors dépôt>
set -eu

[ $# -eq 1 ] || { echo "usage : sh scripts/new-release-key.sh <dossier hors dépôt>"; exit 2; }
OUT=$1
case "$(cd "$(dirname "$OUT")" 2>/dev/null && pwd)/" in
	"$(git rev-parse --show-toplevel 2>/dev/null || echo /nonexistent)"/*) echo "ÉCHEC : dossier dans le dépôt"; exit 1 ;;
esac
umask 077
mkdir -p "$OUT"
KEY=$OUT/cloisonos-release-signing.key
CRT=$OUT/cloisonos-release-signing.crt
[ ! -e "$KEY" ] || { echo "ÉCHEC : $KEY existe déjà"; exit 1; }

openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -aes-256-cbc -out "$KEY"
openssl req -new -x509 -key "$KEY" -sha384 -days 1826 -out "$CRT" \
	-subj "/O=CloisonOS/CN=CloisonOS signature des versions du client Windows" \
	-addext "basicConstraints=critical,CA:FALSE" \
	-addext "keyUsage=critical,digitalSignature" \
	-addext "extendedKeyUsage=codeSigning"
chmod 644 "$CRT"
echo "Clé chiffrée : $KEY (à ranger dans KeePass, puis effacer : shred -u)"
echo "Certificat   : $CRT (public)"
printf 'Empreinte SHA-256 du certificat : '
openssl x509 -in "$CRT" -outform DER | sha256sum | cut -c1-64
