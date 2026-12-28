# client-windows

Client nomade Windows de CloisonOS ([ADR-0033](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/ADR-0033-windows-nomad-client.md)) : accès IKEv2 à une passerelle CloisonOS, en **UDP** ou en **TCP** (RFC 9329), au choix explicite, sans repli de l'un à l'autre.

- **Phase** : prototype (cœur strongSwan, couche Wintun, interface de phase zéro), essayé sur une VM Windows 11 de banc face à une passerelle FreeBSD ; à ne pas utiliser en production.
- **Publications suspendues** depuis le 28 décembre 2026 : aucune nouvelle version ne paraît pour l'instant, et les pré-versions v0.0.1-rc.3 et v0.0.1-rc.4 ont été retirées.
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
  - service Windows (`charon-svc`), `kernel-iph`, `socket-win`, `winhttp` ;
  - ESP en espace utilisateur : `libipsec` et `kernel-libipsec`, avec Wintun ;
  - VICI, `swanctl`, `pki`.
- **Résultat** : `build/dist/`, à copier sur la **VM Windows de test**, jamais sur un poste de travail.

**Limites connues du prototype** (client-windows#1) :
- l'ESP brut n'est pas pris en charge : l'encapsulation UDP est imposée (`encap = yes`) ;
- pas d'accès aux clés du magasin Windows : le certificat de test est un fichier, sur le banc seulement ;
- VICI écoute sur `127.0.0.1:4502` sans authentification, ce qui n'est tolérable que sur une VM isolée.

## Interface de phase zéro (client-windows#4)

Interface de démarrage, **pour aller vite** (ADR-0033) : **PowerShell 5.1 avec WPF et XAML**, intégrés à Windows 10 et 11. Elle sera remplacée par l'interface v1 compilée (client-windows#5).

| Fichier | Rôle |
|---|---|
| `gui/CloisonInterface.ps1` | fenêtre et icône de la barre des tâches : choix du profil, connexion, déconnexion, état, journal du service |
| `gui/CloisonWindow.xaml` | description de la fenêtre |
| `gui/CloisonNomade.psm1` | logique testable : validation des profils, génération de `swanctl.conf`, état du tunnel, contrôle des droits |
| `tools/Import-CloisonProfile.ps1` | import d'un profil, en administrateur |
| `config/strongswan.conf` | configuration du service : ports locaux 14600 et 14601, modules nécessaires seulement |
| `profiles/exemple/profile.json` | exemple de profil, sans secret |

**Fonctionnement** :
- l'interface tourne **sans privilège** et refuse de démarrer en administrateur ;
- elle pilote le service par `swanctl.exe` : `--load-all --clear --file <profil>`, `--initiate`, `--terminate`, `--list-sas`, et `--log` pour le journal ;
- profil en **TCP** : elle lance le relais `cloison-ikev2-tcpd` en mode client (`127.0.0.1:14500` vers la passerelle, port 443 par défaut) ; charon lui envoie l'IKE et l'ESP. Profil en **UDP** : charon parle directement à la passerelle. Le transport est fixé par le profil, sans repli ;
- l'interface ne lance un programme, et ne charge un profil, que depuis un dossier modifiable par SYSTEM et les administrateurs seulement ;
- fermer la fenêtre la range dans la barre des tâches ; « Quitter » ferme le tunnel. En TCP, le relais s'arrête avec l'interface.

**Profil** (`profile.json`, sans secret) : `name`, `gateway`, `transport` (`udp` ou `tcp`), `ca` (fichier de l'autorité de la passerelle), et en option `gateway_id`, `tcp_port`, `remote_ts` (tunnel partagé ; tunnel complet par défaut). Toute clé inconnue ou valeur invalide est refusée. `swanctl.conf` est **généré depuis un modèle fixe** :
- suites IKE `aes256gcm16-prfsha512-ecp384` et `aes256gcm16-prfsha384-ecp384`, ESP `aes256gcm16-ecp384` (ADR-0009) ;
- signature RFC 7427 en SHA-2 exigée de la passerelle ;
- ESP toujours encapsulé dans UDP.

**Import** (en administrateur) :

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File tools\Import-CloisonProfile.ps1 -Source <dossier du profil> `
    -Certificate <poste.crt> -Key <poste.key> -User <DOMAINE\compte>
```

`-ExecutionPolicy RemoteSigned` est nécessaire : la politique par défaut de Windows 11 (`Restricted`) bloque tout script, y compris sous Program Files.

Le profil est copié sous `%ProgramData%\CloisonOS\profiles\<nom>\`, héritage des droits coupé. Seuls SYSTEM et les administrateurs peuvent y écrire. La clé n'est lisible que par eux et par le compte `-User`.

**Tests** (sans service ni élévation) : `powershell.exe -NoProfile -STA -File gui\tests\Test-Client.ps1`. 45 contrôles passent sur Windows PowerShell 5.1, dont le chargement de la fenêtre.

**CI** (`.github/workflows/ci.yml`, runner Windows Server 2025, Windows PowerShell 5.1) : `ci\check-powershell.ps1` contrôle l'encodage (UTF-8 avec BOM, sans lequel PowerShell 5.1 corrompt les accents), l'analyse syntaxique, PSScriptAnalyzer (celui de l'image, rien n'est téléchargé ; règles dans `ci\PSScriptAnalyzerSettings.psd1`) et lance les tests. La même commande tourne sur le poste.

**Limites connues de la phase zéro** :
- **clé du poste en fichier**, lisible par le compte de l'utilisateur, car `swanctl` la lit et la transmet au service. Banc seulement, en attendant le module CNG (lot 2) ;
- VICI en TCP local sans authentification (tube nommé avec liste d'accès en v1) ;
- ne fonctionne pas en Constrained Language Mode (postes sous WDAC) ;
- installation et service : par le `.msi` ou `tools\Install-CloisonOS.ps1` (voir Versions).

## Versions (client-windows#6)

Les publications sont suspendues. Chaque version comprend, sur la page des versions GitHub :

| Fichier | Rôle |
|---|---|
| `CloisonOS-<version>.msi` | **installation recommandée** : service `cloison-nomade` (LocalSystem, démarrage automatique), fichiers sous `C:\Program Files\CloisonOS`, raccourci du menu Démarrer |
| `CloisonOS-<version>.zip` | même contenu, pour l'inspection et les administrateurs (`tools\Install-CloisonOS.ps1`) |
| `CloisonOS-<version>-sources.tar.gz` | sources correspondantes : dépôt, relais, archives de strongSwan, OpenSSL et Wintun (GPLv2 de strongSwan) |
| `CloisonOS-<version>-MANIFEST.sha256` | empreinte de chaque fichier livré |
| `SHA256SUMS`, `SHA256SUMS.p7s` | empreintes des trois paquets, et leur **signature** (CMS détaché, ECDSA P-384, SHA-384) |

### Vérifier une version, avant toute installation

Empreinte du certificat de signature des versions : `4ac7fc9e53d63ca974d947beb8974cf8f2c9c095b47dbda92881389b35cb75b6`

Certificat auto-signé ECDSA P-384, valable jusqu'au 22 décembre 2031, usage signature seulement : [`signature/cloisonos-release-signing.crt`](signature/cloisonos-release-signing.crt). La signature `SHA256SUMS.p7s` le contient déjà : c'est l'empreinte ci-dessus qui fait foi. Comparer avec celle publiée sur un autre canal (site, documentation) avant la première installation.

Dans PowerShell, sans élévation, dans le dossier des fichiers téléchargés (Windows seul, aucun outil tiers) :

```powershell
$attendu = '4ac7fc9e53d63ca974d947beb8974cf8f2c9c095b47dbda92881389b35cb75b6'
Add-Type -AssemblyName System.Security
$contenu = New-Object System.Security.Cryptography.Pkcs.ContentInfo -ArgumentList (,[IO.File]::ReadAllBytes("$PWD\SHA256SUMS"))
$cms = New-Object System.Security.Cryptography.Pkcs.SignedCms -ArgumentList $contenu, $true
$cms.Decode([IO.File]::ReadAllBytes("$PWD\SHA256SUMS.p7s"))
$cms.CheckSignature($true)   # erreur si SHA256SUMS a été modifié
$fp = -join ([Security.Cryptography.SHA256]::Create().ComputeHash($cms.SignerInfos[0].Certificate.RawData) | ForEach-Object { $_.ToString('x2') })
if ($fp -ne $attendu) { throw "Certificat inattendu : $fp" }
foreach ($l in Get-Content .\SHA256SUMS) {
    $h, $f = $l -split '  ', 2
    if (Test-Path $f) { if ((Get-FileHash $f -Algorithm SHA256).Hash.ToLower() -ne $h) { throw "Empreinte différente : $f" } else { "$f : conforme" } }
}
```

Installation :
- **`.msi`** : une fois vérifié, `Unblock-File` sur le fichier, puis double-clic ou `msiexec /i CloisonOS-<version>.msi`. Le service Windows Installer installe lui-même, sans rien exécuter depuis le dossier de téléchargement. **Mise à jour** : installer le nouveau `.msi` par-dessus l'ancien. L'ancienne version est retirée après la mise en place de la nouvelle, ce qui conserve le service, les profils et les journaux. Une pré-version remplace une autre de même numéro (`0.0.1-rc.1` → `0.0.1-rc.2`). Une version antérieure à celle installée est refusée.
- **`.zip`** : une fois vérifié, `Unblock-File` sur l'archive, puis, **en administrateur**, l'extraire sous `C:\Program Files` (par exemple `Expand-Archive CloisonOS-<version>.zip 'C:\Program Files\CloisonOS-installation'`) et lancer `tools\Install-CloisonOS.ps1` depuis ce dossier. Le script refuse un dossier modifiable par un utilisateur, compare chaque fichier à `MANIFEST.sha256` (aucun fichier non prévu), copie sous `C:\Program Files\CloisonOS`, vérifie à nouveau, puis installe le service et le raccourci. Désinstallation : `tools\Uninstall-CloisonOS.ps1`.

Tant qu'aucun certificat de signature de code n'est disponible, le `.msi` et les binaires ne sont pas signés Authenticode : Windows affiche « Éditeur inconnu ». Seule la signature CMS ci-dessus les couvre.

### Construire et publier une version

1. **Construction locale**, pour le développement (WSL/Ubuntu, avec en plus `wixl msitools` et rustup) :
   ```sh
   sh scripts/build-wsl.sh && sh scripts/build-relay.sh && python3 -I scripts/package.py 0.0.1
   ```
   Résultat dans `build/release/`. Ses binaires diffèrent de ceux de la CI, car les versions de MinGW et de GCC ne sont pas les mêmes.
2. **Étiquette signée** `v<version>` sur `main` : le workflow `Version` (`.github/workflows/release.yml`) construit, ajoute l'attestation de provenance GitHub, refait une construction indépendante dans un autre chemin et la compare (fichiers livrés et `.zip` identiques), puis crée une **version brouillon, non signée**. Une étiquette avec suffixe (`v0.0.1-rc.4`) donne un brouillon déjà marqué **pré-version**. Un lancement manuel du workflow construit et compare, sans version.
3. **Construction indépendante** par le porteur, dans le même système que la CI (Ubuntu 24.04, image épinglée par empreinte, podman ou docker) : `sh scripts/build-container.sh <version> v<version>`.
4. **Signature hors ligne** par le porteur : `sh scripts/sign-release.sh v<version> signature/cloisonos-release-signing.crt <clé>`. La phrase de passe de la clé est demandée, ou lue selon `SIGN_PASSIN` (syntaxe `-passin` d'OpenSSL, par exemple `fd:3`), pour ne jamais l'écrire sur disque. Le script :
   - vérifie l'attestation de chaque paquet et `SHA256SUMS` ;
   - exige que les fichiers livrés et le `.zip` soient identiques à la construction indépendante ;
   - signe `SHA256SUMS`, vérifie la signature et l'empreinte du certificat épinglée ci-dessus ;
   - ajoute `SHA256SUMS.p7s` au brouillon.

   La clé ne passe jamais par la CI.
5. **Publication** après relecture : `gh release edit v<version> --draft=false`.

**Construction reproductible** :
- préfixes de compilation fixes ;
- chemins retirés (`-ffile-prefix-map`, `--remap-path-prefix`) ;
- date issue de `SOURCE_DATE_EPOCH` (dernier commit) ;
- `.zip` à ordre, dates et droits fixes.

Deux constructions dans deux chemins différents donnent les mêmes binaires et le même `.zip`. Le `.msi` n'est pas identique octet par octet (code de paquet et dates propres à `wixl`), mais son contenu l'est.

**Durcissement de la compilation** (correctif `0002-windows-safe-paths`) :
- Sous Windows, un chemin compilé comme `/cloisonos/...` désigne la racine du lecteur, où tout utilisateur peut créer un dossier. Le service SYSTEM y aurait lu une configuration déposée.
- `strongswan.conf` et le dossier de `swanctl` sont donc cherchés à côté de l'exécutable, sous Program Files.
- OpenSSL ne charge aucun `openssl.cnf`, et il est compilé sans chargement dynamique de code (`no-dso`, `no-module`, `no-engine`).
- `kernel-wfp`, inutilisé avec Wintun, n'est plus compilé.

**Adresses virtuelles sous Windows** (correctif `0003-windows-virtual-ip`) :
- strongSwan 6.2.0 pour Windows ne pose pas l'adresse attribuée par la passerelle : `add_ip()` de `kernel-iph` n'est pas implémenté.
- De plus, les routes ne trouvent pas l'interface Wintun (`ipsec0`), cherchée par son GUID et non par son nom.
- Le correctif pose et retire l'adresse virtuelle sur l'interface du tunnel, et cherche aussi les interfaces par leur nom.
- Sans lui, le CHILD_SA d'un profil nomade échoue (« no acceptable traffic selectors »).
- Les attributs DNS reçus sont appliqués par le correctif suivant, `0004-windows-dns`.

**DNS du tunnel sous Windows** (correctif `0004-windows-dns`, #12) : strongSwan pour Windows ignorait les serveurs DNS et les domaines envoyés par la passerelle (« handling INTERNAL_IP4_DNS attribute failed »). Le service les applique désormais lui-même :
- **serveurs DNS** sur l'interface du tunnel (`ipsec0`, réglable par `charon.plugins.kernel-iph.dns_interface`) ;
- **suffixe de connexion** : le premier domaine reçu ;
- **une règle NRPT par domaine** (`CloisonOS-<n>`) : seuls ces domaines passent par le DNS du tunnel, c'est le **DNS partagé**. Le reste suit le DNS habituel du poste.

Tout est retiré à la déconnexion, et les règles restées d'un arrêt brutal sont retirées au démarrage du service. Le résumé de l'interface montre l'étape « DNS appliqué ». Windows 10 2004 ou ultérieur est nécessaire (`SetInterfaceDnsSettings`).

Essai dans la VM du banc :
- pendant le tunnel, `icmp.cloison.internal` se résout sans serveur explicite (sonde `203.0.113.254`, ping 2 à 6 ms) ;
- les noms d'Internet se résolvent toujours ;
- après la déconnexion, il ne reste ni règle, ni DNS sur l'interface.

## Limites connues

Cette section aide à distinguer un vrai défaut de ce qui est voulu, natif ou indépendant de CloisonOS. Elle servira de base à la page « Base de connaissances » du site.

- **Voulu** : choix de sécurité de CloisonOS, qui ne sera pas « corrigé ».
- **Natif** : limite d'un composant tiers (strongSwan, Windows) ou du protocole lui-même.
- **Défaut connu** : un ticket est ouvert.

### Performances (natif)
- **Le débit est limité surtout par charon, le cœur strongSwan, sous Windows.**
  - Mesures (banc du 2026-12-23 : VM Windows 11 sous Hyper-V, 8 processeurs logiques, passerelle FreeBSD, IKEv2 sur TCP, AES-GCM-256) : environ **77 Mbit/s en réception**, **114 Mbit/s en envoi** et **3 à 4 ms** de latence.
  - Pendant une réception, `charon-svc` consomme plus d'un cœur.
  - Sous Windows, strongSwan traite l'ESP en espace utilisateur (libipsec), sans pile IPsec du noyau. Le coût est dans le traitement de chaque paquet : passages entre fils, verrous, appels système, lecture de Wintun.
  - Ni le chiffrement (AES-GCM par OpenSSL, avec les instructions AES-NI) ni le relais `cloison-ikev2-tcpd` (environ 1 Gbit/s sur banc local) ne sont le facteur limitant.
  - Aucun réglage de `strongswan.conf` n'y change rien.
- **Cible du produit** : 20 à 100 Mbit/s pour les usages courants et les gros besoins applicatifs, 1 Gbit/s au plus. Les mesures couvrent les usages courants.
- **TCP dans TCP**, en mode TCP (RFC 9329) : une application qui parle TCP dans le tunnel passe par une seconde connexion TCP. En cas de pertes sur le réseau, les deux couches retransmettent, et le débit baisse plus qu'en UDP. C'est inhérent à l'encapsulation TCP. Le mode UDP est préférable quand le réseau le permet.
- **Plafond par tunnel côté passerelle** (ADR-0034, à venir) : 20 Mbit/s en réception et 10 Mbit/s en envoi par défaut, réglables. C'est un plafond voulu d'équité entre utilisateurs.

### Cryptographie et algorithmes (voulu)
- **Suites ANSSI seulement, sans dégradation** (ADR-0009). IKE : AES-256-GCM, PRF SHA-512 ou SHA-384, ECP-384. ESP : AES-256-GCM. Un pair qui ne les accepte pas est refusé, et aucune suite plus faible n'est proposée.
- **Signature IKEv2 RFC 7427 obligatoire**, avec SHA-2. La méthode 1 (RSA avec SHA-1) est refusée : FortiClient VPN gratuit, qui n'offre qu'elle, ne peut pas se connecter à une passerelle CloisonOS.
- **Ni IKEv1, ni DES/3DES, ni MD5, ni SHA-1** pour l'authentification, ni groupes DH de moins de 2048 bits. Seule la détection de NAT d'IKEv2 utilise SHA-1, comme le protocole l'impose.
- **Authentification par certificat** pour cette version. La méthode cible est encore à décider (ADR-0033).

### Fonctionnement sous Windows
- **DNS du tunnel en mode partagé seulement** (voulu, pour l'instant). Seuls les domaines envoyés par la passerelle passent par le DNS du tunnel, grâce aux règles NRPT. Le mode « tout le DNS par le tunnel » viendra avec le tunnel complet.
- **Mode UDP et service IKE de Windows** (natif). Le service Windows IKEEXT peut occuper les ports UDP 500 et 4500, dont charon a besoin en mode UDP : il faut alors arrêter IKEEXT, ou préférer le mode TCP. Le mode TCP n'est pas concerné : le relais local écoute sur `127.0.0.1:14500`.
- **Politique d'exécution PowerShell** (natif). Windows 11 bloque par défaut les scripts non signés (`Restricted`). L'import de profil se lance donc avec `-ExecutionPolicy RemoteSigned`.
- **Interface de phase zéro** (voulu). Elle est écrite en PowerShell et WPF en attendant l'interface compilée de la v1 (ADR-0033).

### Côté passerelle (indépendant du poste)
- **FreeBSD 15 corrompait les réponses** reçues par le relais de la passerelle, quand le délestage des sommes de contrôle est actif sur `lo0`. CloisonOS le contourne par configuration ; le correctif du noyau est à proposer à FreeBSD (Cloison-OS/cloisonos#31). Le poste n'y est pour rien.

## Licence

- Code propre au dépôt : [BSD-2-Clause](LICENSE).
- Correctifs de strongSwan et composants tiers : chacun garde sa licence, voir [LICENCES.md](LICENCES.md), [STRONGSWAN.md](STRONGSWAN.md) et [WINTUN.md](WINTUN.md). `wintun.dll` n'est pas un logiciel libre.
- Nom et logos : exclus de la licence, voir [MARQUES.md](MARQUES.md).
