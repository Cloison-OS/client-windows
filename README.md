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

## Licence

Code propre au dépôt : [BSD-2-Clause](LICENSE).
strongSwan est sous GPLv2 : un client qui l'embarque est distribué selon ses termes, ou sous licence commerciale de l'éditeur. La frontière avec l'interface, qui tourne dans un processus séparé et communique par VICI, reste à valider juridiquement (ADR-0033).
