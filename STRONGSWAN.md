# strongSwan dans ce client

Le cœur IKEv2 de ce client est [strongSwan](https://strongswan.org/), que nous modifions pour Windows. Nous remercions ses auteurs.

| | |
|---|---|
| Composant | strongSwan 6.2.0 : `charon-svc.exe` (démon), `swanctl.exe` (commande) |
| Titulaires | les auteurs de strongSwan, dont secunet Security Networks AG ; mentions en tête de chaque fichier source |
| Licence | GPL version 2 ou, au choix, toute version ultérieure ([avis](https://github.com/strongswan/strongswan/blob/master/LICENSE), [texte](patches/strongswan/COPYING)) |
| Archive | `strongswan-6.2.0`, SHA-256 `d67e527b9d5c4293e5f018e58736e2617f51a2c1761665ca1b6ff34cf3a0421c`, signature des auteurs vérifiée |

## Nos modifications (2026)

Elles sont dans [`patches/strongswan/`](patches/strongswan/), **sous la licence de strongSwan**, GPL version 2 ou ultérieure, et non sous la licence BSD du dépôt.

| Fichier | Objet |
|---|---|
| `0001-wintun-tun-device.patch`, `tun_device_wintun.c` | carte virtuelle Wintun pour l'ESP en espace utilisateur |
| `0002-windows-safe-paths.patch` | chemins sûrs sous Windows |
| `0003-windows-virtual-ip.patch` | adresses virtuelles sous Windows |
| `0004-windows-dns.patch` | DNS du tunnel sous Windows |

Ces modifications ne viennent pas du projet strongSwan : **ne lui signalez pas** un défaut de ce client, ouvrez un ticket ici.

## Lien avec les autres composants

| Composant | Lien avec strongSwan |
|---|---|
| Interface et scripts (BSD-2-Clause) | processus séparés ; échanges par VICI, sur une socket locale |
| `cloison-ikev2-tcpd` (BSD-2-Clause) | processus séparé ; échanges par le réseau local |
| OpenSSL 3 (Apache-2.0) | DLL chargée par le démon |
| `wintun.dll` (propriétaire, [WINTUN.md](WINTUN.md)) | DLL chargée par le démon |

La licence de strongSwan s'étend à l'ensemble que strongSwan forme avec les modules qui lui sont liés. Deux conséquences :

- **OpenSSL 3** : sa licence est compatible avec la GPL version 3, pas avec la version 2. L'ensemble est donc à distribuer selon la **GPL version 3**, ce que permet la mention « ou ultérieure ».
- **`wintun.dll`** : elle n'est pas libre, et l'exception prévue par strongSwan pour certaines bibliothèques ne la cite pas. **Aucune version de ce client n'est publiée tant que ce point n'est pas réglé** avec les titulaires de strongSwan. Les pré-versions v0.0.1-rc.3 et v0.0.1-rc.4 ont été retirées le 28 décembre 2026.

## Sources

Chaque version est accompagnée de l'archive de ses sources : strongSwan, OpenSSL, nos correctifs et les scripts de construction.

strongSwan est un nom ou une marque de ses titulaires. CloisonOS n'est ni affilié au projet strongSwan ou à secunet, ni approuvé par eux.
