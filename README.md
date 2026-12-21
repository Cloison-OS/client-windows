# client-windows

Client nomade Windows de CloisonOS ([ADR-0033](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/ADR-0033-windows-nomad-client.md)) : accès IKEv2 à une passerelle CloisonOS, en **UDP** ou en **TCP** (RFC 9329), au choix explicite, sans repli de l'un à l'autre.

- **Phase** : conception, pas encore de code.
- **Pourquoi un client propre** : aucun client du marché ne réunit les trois exigences du client nomade ([ADR-0019](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/ADR-0019-remote-access-vpn.md)) :
  - signature RFC 7427 en SHA-2 ;
  - IKEv2 sur TCP (RFC 9329) ;
  - mode configuration avec au moins l'adresse, le masque et le DNS.

## Architecture (décidée)

| Élément | Rôle |
|---|---|
| Cœur **strongSwan** (charon), en service Windows | IKEv2 : RFC 7427, EAP, authentification multiple, mode configuration ; le même cœur que la passerelle (`cloison-ikev2d`) |
| **ESP en espace utilisateur** (`kernel-libipsec`) + **Wintun** | Windows ne sait pas mettre l'ESP dans TCP ; la carte virtuelle signée Wintun évite d'écrire un pilote noyau |
| **Interface légère** | icône de la barre des tâches, import du profil, connexion, état et journaux ; elle pilote le service par VICI |
| `cloison-ikev2-tcpd` en mode client (proposé) | relais local qui transporte l'IKE et l'ESP en TCP (RFC 9329) ; même code Rust que la passerelle ([helpers#5](https://github.com/Cloison-OS/helpers/issues/5)) |

## Authentification
- **Pour démarrer** : certificat seul, signature RFC 7427 en SHA-256 ou plus, clé non exportable. Il faut écrire un module d'accès aux clés du magasin Windows (API CNG), car strongSwan ne connaît que PKCS#11 (cartes à puce).
- **Méthode cible** : à arbitrer, dans une seconde partie. Options : carte PIV avec PIN, certificat puis EAP avec TOTP, ou certificat de courte durée après une connexion forte.
- **Exclu** ([ADR-0009](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/ADR-0009-crypto-policy.md)) : la méthode 1 (RSA avec SHA-1), EAP-MSCHAPv2, le mot de passe seul.

## Compilation du prototype (lot 1)

Compilation croisée depuis WSL/Ubuntu avec MinGW-w64. La CI GitHub viendra pour les versions officielles.

```sh
sudo apt install gcc-mingw-w64-x86-64 binutils-mingw-w64-x86-64 mingw-w64-x86-64-dev \
    autoconf automake libtool pkg-config gperf bison flex
sh scripts/build-wsl.sh
```

- **Sources épinglées** et vérifiées par SHA-256 :
  - OpenSSL 3.5.10, branche à support long ;
  - strongSwan 6.2.0, dont la signature GPG a été vérifiée avec la clé de publication `948F158A4E76A27BF3D07532DF42C170B34DBA77`.
- **Wintun 0.14.1**, empreinte publiée sur wintun.net vérifiée. `wintun.dll` (amd64) est livrée sans modification à côté des exécutables, ce que permet sa licence pour un logiciel qui n'utilise que l'API de `wintun.h`.
- **Correctifs strongSwan** (`patches/strongswan/`, étape 1B) :
  - couche Wintun pour `tun_device` (`tun_device_wintun.c`, sous la licence de strongSwan) ;
  - dans le routeur de `kernel-libipsec` : paire de sockets au lieu d'un tube, et mode non bloquant par `ioctlsocket` ;
  - un fil de réveil relaie l'événement de lecture de Wintun vers une paire de sockets, que `poll()` sait surveiller sous Windows ;
  - `wintun.dll` est chargée seulement depuis le dossier de l'application ou `System32`.
- **Configuration minimale** :
  - IKEv2 seul, OpenSSL ;
  - service Windows (`charon-svc`), `kernel-wfp`, `kernel-iph`, `socket-win`, `winhttp` ;
  - ESP en espace utilisateur : `libipsec` et `kernel-libipsec`, avec Wintun ;
  - VICI, `swanctl`, `pki`.
- **Résultat** : `build/dist/`, à copier sur la **VM Windows de test**, jamais sur un poste de travail.

**Limites connues du prototype** (client-windows#1) :
- couche Wintun **compilée mais pas encore éprouvée** sur Windows : l'essai est à faire sur la VM de test ;
- `kernel-wfp` et `kernel-libipsec` sont tous deux compilés. Pour la voie Wintun, il faut ne charger que `kernel-libipsec` (liste `charon.load`) et imposer l'encapsulation UDP (`encap = yes`), car l'ESP brut n'est pas pris en charge ;
- pas d'accès aux clés du magasin Windows : le certificat de test est un fichier, sur le banc seulement ;
- VICI écoute sur `127.0.0.1:4502` sans authentification, ce qui n'est tolérable que sur une VM isolée.

## Licence

Code propre au dépôt : [BSD-2-Clause](LICENSE).
strongSwan est sous GPLv2 : un client qui l'embarque est distribué selon ses termes, ou sous licence commerciale de l'éditeur. La frontière avec l'interface, qui tourne dans un processus séparé et communique par VICI, reste à valider juridiquement (ADR-0033).
