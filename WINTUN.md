# Wintun dans ce client

Le client Windows de CloisonOS est un logiciel libre, **à l'exception d'un composant** : `wintun.dll`. Ce fichier dit ce qu'il est, à qui il appartient et comment nous l'utilisons.

| | |
|---|---|
| Composant | `wintun.dll`, version 0.14.1, amd64 |
| Rôle | carte réseau virtuelle du tunnel : la DLL installe et pilote le pilote de noyau Wintun |
| Titulaire | WireGuard LLC, tous droits réservés |
| Origine | archive officielle `wintun-0.14.1.zip` de [wintun.net](https://www.wintun.net/) |
| SHA-256 de l'archive | `07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51` |
| SHA-256 de `wintun.dll` | `e5da8447dc2c320edc0fc52fa01885c103de8c118481f683643cacc3220dafce` |
| Licence | licence des binaires précompilés de Wintun (*Prebuilt Binaries License*), [texte](https://github.com/WireGuard/wintun/blob/master/prebuilt-binaries-license.txt) |

## Ce que dit sa licence

Ce résumé n'a pas valeur de licence ; le texte d'origine fait foi. La DLL est concédée, non vendue, et n'est pas un logiciel libre :

- elle ne peut être ni modifiée, ni décompilée ;
- ses mentions de propriété restent en place ;
- elle n'est redistribuable qu'avec un logiciel qui l'utilise par la seule interface publique de `wintun.h` ;
- le nom de WireGuard LLC, de WireGuard ou de Wintun ne sert pas à promouvoir un produit ;
- elle est fournie sans garantie.

Le code source de Wintun, distinct de ces binaires, est publié par ses auteurs sous GPL version 2 ([dépôt](https://github.com/WireGuard/wintun)).

## Comment nous l'utilisons

- **Non modifiée** : le fichier signé par WireGuard LLC, tel quel ; la construction contrôle l'empreinte de l'archive.
- **Par `wintun.h` seulement**, depuis [`tun_device_wintun.c`](patches/strongswan/src/libstrongswan/networking/tun_device_wintun.c).
- **Chargée par le démon** : `charon-svc.exe` (strongSwan) la charge pour créer la carte virtuelle, depuis le dossier de l'application ou `System32`. Ce point concerne aussi la licence de strongSwan : voir [STRONGSWAN.md](STRONGSWAN.md).
- **Absente de ce dépôt** : elle est téléchargée à la construction.

## Si vous reprenez ce client

La licence BSD-2-Clause du dépôt ne vous donne aucun droit sur `wintun.dll` : vous devez respecter vous-même la licence de WireGuard LLC.

Wintun et WireGuard sont des noms ou marques de leurs titulaires. CloisonOS n'est ni affilié à WireGuard LLC, ni approuvé par elle.
