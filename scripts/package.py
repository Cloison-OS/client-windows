#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
#
# Assemble une version du client Windows (client-windows#6) à partir de build/dist/bin
# (scripts/build-wsl.sh, scripts/build-relay.sh) : arborescence CloisonOS-<version>/,
# manifeste des empreintes, archive .zip reproductible, installeur .msi (wixl), archive des
# sources (licence GPLv2 de strongSwan) et SHA256SUMS. Bibliothèque standard seule.
#
# Usage : python3 -I scripts/package.py <version>   (depuis la racine du dépôt)
# Résultat : build/release/

import gzip
import hashlib
import json
import os
import posixpath
import re
import shutil
import subprocess
import sys
import tarfile
import time
import uuid
import zipfile
from xml.sax.saxutils import quoteattr

ROOT = os.getcwd()
BUILD = os.path.join(ROOT, "build")
BIN = os.path.join(BUILD, "dist", "bin")
OUT = os.path.join(BUILD, "release")

# Nom du service Windows et de l'application (ADR-0022 ; nom du client à arrêter).
SERVICE = "cloison-nomade"
PRODUCT = "CloisonOS VPN"

# Identifiant de mise à niveau du MSI : fixe pour toute la vie du produit.
UPGRADE_CODE = "6f1f0a52-5a8e-4f6b-9d1c-3b7a2c9e4d10"
# Composants sans fichier (dossiers, raccourci) : identifiants fixes. Les autres sont
# dérivés du chemin par wixl (Guid="*"), donc stables d'une version à l'autre.
# Espace de noms des identifiants dérivés (code produit par version).
NS = uuid.UUID("0c7e2f3a-9b1d-4e8f-a6c5-d4b3a2f1e0c9")

BINARIES = ["charon-svc.exe", "swanctl.exe", "libcrypto-3-x64.dll", "wintun.dll",
            "cloison-ikev2-tcpd.exe"]
GUI = ["gui/CloisonInterface.ps1", "gui/CloisonNomade.psm1", "gui/CloisonWindow.xaml",
       "gui/assets/cloison-os-icone-256.png", "gui/assets/cloison-os-bouclier-256.png",
       "gui/assets/cloison-os-bouclier-16.png", "gui/assets/cloison-os-bouclier-24.png",
       "gui/assets/cloison-os-bouclier-32.png", "gui/assets/cloison-os-bouclier-48.png",
       "gui/assets/cloison-os.ico"]
TOOLS = ["tools/Import-CloisonProfile.ps1", "tools/Remove-CloisonProfile.ps1"]
ZIP_ONLY = ["tools/Install-CloisonOS.ps1", "tools/Uninstall-CloisonOS.ps1"]


def fail(msg):
    sys.exit(f"ÉCHEC : {msg}")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def epoch():
    v = os.environ.get("SOURCE_DATE_EPOCH")
    if v is None:
        v = subprocess.run(["git", "log", "-1", "--format=%ct"], capture_output=True,
                           text=True, check=True).stdout.strip()
    return int(v)


# Versions des composants tiers livrés : une seule source pour NOTICE.txt et pour
# licenses/components.json, que lit la fenêtre « À propos et licences » de l'interface.
STRONGSWAN = "6.2.0"
OPENSSL = "3.5.10"
WINTUN = "0.14.1"
SOURCES_URL = "https://github.com/Cloison-OS/client-windows/releases/tag/v{v}"


def helpers_commit():
    """Commit de helpers dont vient le relais (scripts/build-relay.sh)."""
    return subprocess.run(["git", "-C", os.path.join(BUILD, "src", "helpers"), "rev-parse",
                           "--short=12", "HEAD"], capture_output=True, text=True,
                          check=True).stdout.strip()


def components(version):
    """Composants livrés, pour licenses/components.json (fichier = texte de licence)."""
    return {
        "product": PRODUCT,
        "version": version,
        "sources": SOURCES_URL.format(v=version),
        "components": [
            {"name": "Client nomade CloisonOS (interface, scripts)", "version": version,
             "license": "BSD-2-Clause", "file": "CloisonOS-client-windows.txt"},
            {"name": "cloison-ikev2-tcpd (relais IKEv2 et ESP sur TCP)",
             "version": "helpers " + helpers_commit(), "license": "BSD-2-Clause",
             "file": "cloison-ikev2-tcpd.txt"},
            {"name": "strongSwan (charon-svc, swanctl), avec correctifs", "version": STRONGSWAN,
             "license": "GPL-2.0-or-later", "file": "strongSwan.txt"},
            {"name": "OpenSSL (libcrypto)", "version": OPENSSL, "license": "Apache-2.0",
             "file": "OpenSSL-Apache-2.0.txt"},
            {"name": "Wintun (pilote, DLL signée non modifiée)", "version": WINTUN,
             "license": "Licence des binaires précompilés de Wintun", "file": "Wintun.txt"},
        ],
    }


def licenses(dest, version):
    """Licences des composants livrés, leur liste (components.json) et l'avis sur les sources."""
    src = os.path.join(BUILD, "src")
    swan = os.path.join(src, f"strongswan-{STRONGSWAN}")
    pairs = [
        (os.path.join(ROOT, "LICENSE"), "CloisonOS-client-windows.txt"),
        (os.path.join(src, "helpers", "LICENSE"), "cloison-ikev2-tcpd.txt"),
        (os.path.join(src, f"openssl-{OPENSSL}", "LICENSE.txt"), "OpenSSL-Apache-2.0.txt"),
        (os.path.join(src, "wintun", "LICENSE.txt"), "Wintun.txt"),
    ]
    os.makedirs(dest)
    for s, d in pairs:
        if not os.path.isfile(s):
            fail(f"licence absente : {s}")
        shutil.copyfile(s, os.path.join(dest, d))
    # strongSwan : un seul texte, l'avis de licence suivi de la GPLv2 complète.
    parts = []
    for f in ("LICENSE", "COPYING"):
        src_f = os.path.join(swan, f)
        if not os.path.isfile(src_f):
            fail(f"licence absente : {src_f}")
        with open(src_f, encoding="utf-8", errors="strict") as fh:
            parts.append(fh.read().rstrip("\n"))
    with open(os.path.join(dest, "strongSwan.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(parts[0] + "\n\n" + "=" * 78 + "\n\n" + parts[1] + "\n")
    comp = components(version)
    assert sorted(c["file"] for c in comp["components"]) == sorted([d for _, d in pairs] + ["strongSwan.txt"])
    with open(os.path.join(dest, "components.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(comp, f, ensure_ascii=False, indent=2)
        f.write("\n")


NOTICE = """CloisonOS : client nomade Windows, version {v}

Composants livrés :
- strongSwan {swan} (charon-svc.exe, swanctl.exe), GPLv2, avec les correctifs du dépôt
  client-windows (patches/strongswan/) ;
- OpenSSL {ossl} (libcrypto-3-x64.dll), licence Apache 2.0 ;
- Wintun {wintun} (wintun.dll), redistribuée sans modification selon sa licence ;
- cloison-ikev2-tcpd (relais IKEv2 et ESP sur TCP, RFC 9329), BSD-2-Clause ;
- interface et scripts du client, BSD-2-Clause.

Sources : l'archive CloisonOS-{v}-sources.tar.gz de la même version, publiée à côté de ce
fichier sur https://github.com/Cloison-OS/client-windows/releases, contient les sources de
strongSwan et d'OpenSSL, les correctifs, les scripts de compilation et le code du client.

Textes des licences : dossier licenses\, et fenêtre « À propos et licences » de l'interface.
"""


def assemble(version, name):
    tree = os.path.join(OUT, name)
    shutil.rmtree(tree, ignore_errors=True)
    os.makedirs(os.path.join(tree, "bin"))
    for b in BINARIES:
        p = os.path.join(BIN, b)
        if not os.path.isfile(p):
            fail(f"binaire absent : {p}")
        shutil.copyfile(p, os.path.join(tree, "bin", b))
    os.makedirs(os.path.join(tree, "etc"))
    shutil.copyfile(os.path.join(ROOT, "config", "strongswan.conf"),
                    os.path.join(tree, "etc", "strongswan.conf"))
    for rel in GUI + TOOLS:
        d = os.path.join(tree, os.path.dirname(rel))
        os.makedirs(d, exist_ok=True)
        shutil.copyfile(os.path.join(ROOT, rel), os.path.join(tree, rel))
    licenses(os.path.join(tree, "licenses"), version)
    with open(os.path.join(tree, "NOTICE.txt"), "w", encoding="utf-8", newline="\r\n") as f:
        f.write(NOTICE.format(v=version, swan=STRONGSWAN, ossl=OPENSSL, wintun=WINTUN))
    return tree


def files_of(tree):
    out = []
    for d, dirs, files in os.walk(tree):
        dirs.sort()
        for f in sorted(files):
            out.append(os.path.relpath(os.path.join(d, f), tree).replace(os.sep, "/"))
    return sorted(out)


def manifest(tree):
    """MANIFEST.sha256 : empreinte de chaque fichier, vérifiée par l'installation du .zip."""
    lines = [f"{sha256(os.path.join(tree, r))}  {r}" for r in files_of(tree) if r != "MANIFEST.sha256"]
    with open(os.path.join(tree, "MANIFEST.sha256"), "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(lines) + "\n")


def make_zip(tree, name, ts):
    """Archive reproductible : ordre trié, date fixe, droits fixes."""
    path = os.path.join(OUT, f"{name}.zip")
    dt = tuple(time.gmtime(max(ts, 315532800))[:6])
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for rel in files_of(tree):
            info = zipfile.ZipInfo(f"{name}/{rel}", date_time=dt)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            info.create_system = 0
            with open(os.path.join(tree, rel), "rb") as f:
                z.writestr(info, f.read())
    return path


def wxs(tree, version):
    """Source WiX du MSI : fichiers, service, droits du dossier de données, raccourci."""
    def ident(rel):
        return "f_" + re.sub(r"[^A-Za-z0-9_]", "_", rel)[:60] + "_" + hashlib.sha256(rel.encode()).hexdigest()[:8]

    dirs = {}
    for rel in files_of(tree):
        if rel in ("MANIFEST.sha256",) or rel in ZIP_ONLY:
            continue
        dirs.setdefault(os.path.dirname(rel), []).append(rel)

    comps, refs = [], []

    def comp_xml(rel, extra=""):
        cid = "c" + ident(rel)[1:]
        refs.append(cid)
        src = quoteattr(os.path.join(tree, rel))
        return (f'<Component Id="{cid}" Guid="*" Win64="yes">'
                f'<File Id="{ident(rel)}" Source={src} KeyPath="yes"/>{extra}</Component>')

    svc = (f'<ServiceInstall Id="svc" Name="{SERVICE}" DisplayName={quoteattr(PRODUCT)} '
           'Description="Cœur IKEv2 (strongSwan) du client nomade CloisonOS" '
           'Type="ownProcess" Start="auto" ErrorControl="normal" Account="LocalSystem"/>'
           f'<ServiceControl Id="svcctl" Name="{SERVICE}" Start="install" Stop="both" '
           'Remove="uninstall" Wait="yes"/>')

    alldirs = set()
    for d in dirs:
        parts = d.split("/") if d else []
        for i in range(1, len(parts) + 1):
            alldirs.add("/".join(parts[:i]))

    def dir_xml(path):
        parts = [comp_xml(rel, svc if rel == "bin/charon-svc.exe" else "")
                 for rel in dirs.get(path, [])]
        for sub in sorted(d for d in alldirs if posixpath.dirname(d) == path):
            did = "d_" + re.sub(r"[^A-Za-z0-9_]", "_", sub)
            parts.append(f'<Directory Id="{did}" Name="{posixpath.basename(sub)}">{dir_xml(sub)}</Directory>')
        return "".join(parts)

    product_code = str(uuid.uuid5(NS, f"product-{version}"))
    msi_version = re.sub(r"[^0-9.]", "", version.split("-")[0])
    # conhost --headless : aucune console visible. Sous Windows 11, PowerShell s'ouvre sinon
    # dans le Terminal Windows, qui ignore -WindowStyle Hidden (constaté en VM).
    ps = r"[System64Folder]conhost.exe"
    args = ('--headless [System64Folder]WindowsPowerShell\\v1.0\\powershell.exe -NoProfile -STA '
            '-ExecutionPolicy RemoteSigned -File &quot;[INSTALLDIR]gui\\CloisonInterface.ps1&quot;')
    acl = ('&quot;[DATADIR].&quot; /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F '
           '*S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX')
    return f"""<?xml version="1.0" encoding="utf-8"?>
<Wix xmlns="http://schemas.microsoft.com/wix/2006/wi">
  <Product Id="{product_code}" Name={quoteattr(PRODUCT)} Language="1036" Codepage="1252"
           Version="{msi_version}" Manufacturer="CloisonOS" UpgradeCode="{UPGRADE_CODE}">
    <Package InstallerVersion="500" Compressed="yes" InstallScope="perMachine"
             Description={quoteattr(PRODUCT + " " + version)}/>
    <Media Id="1" Cabinet="cloisonos.cab" EmbedCab="yes"/>
    <!-- Jamais de redémarrage automatique : si un fichier reste utilisé, l'installation se
         termine avec le code 3010 (redémarrage nécessaire), et l'utilisateur choisit le moment.
         Constaté en VM : en mode silencieux, Windows Installer redémarrait le poste (1641). -->
    <Property Id="REBOOT" Value="ReallySuppress"/>
    <!-- Icône CloisonOS du raccourci (sinon celle de conhost.exe) et d'« Applications installées ». -->
    <Icon Id="cloisonos.ico" SourceFile={quoteattr(os.path.join(tree, "gui", "assets", "cloison-os.ico"))}/>
    <Property Id="ARPPRODUCTICON" Value="cloisonos.ico"/>
    <!-- Mise à jour : l'ancienne version est retirée APRÈS l'installation de la nouvelle
         (RemoveExistingProducts après InstallExecute), sinon son service est supprimé puis
         recréé sous le même nom, « marqué pour suppression », et ne démarre pas (erreur 1920,
         constatée en VM). Même numéro MSI accepté (pré-versions 0.0.1-rc.N) ; version plus
         récente déjà installée : refus. wixl ne connaît pas MajorUpgrade/@Schedule. -->
    <Upgrade Id="{UPGRADE_CODE}">
      <UpgradeVersion Minimum="0.0.0" Maximum="{msi_version}" IncludeMinimum="yes" IncludeMaximum="yes" Property="CLOISON_PRECEDENTE" MigrateFeatures="yes"/>
      <UpgradeVersion Minimum="{msi_version}" IncludeMinimum="no" OnlyDetect="yes" Property="CLOISON_PLUS_RECENTE"/>
    </Upgrade>
    <Condition Message="Une version plus récente est déjà installée.">NOT CLOISON_PLUS_RECENTE</Condition>
    <InstallExecuteSequence>
      <RemoveExistingProducts After="InstallExecute"/>
    </InstallExecuteSequence>
    <Directory Id="TARGETDIR" Name="SourceDir">
      <Directory Id="ProgramFiles64Folder">
        <Directory Id="INSTALLDIR" Name="CloisonOS">{dir_xml("")}</Directory>
      </Directory>
      <Directory Id="CommonAppDataFolder">
        <Directory Id="DATADIR" Name="CloisonOS">
          <Directory Id="LOGDIR" Name="logs">
            <Component Id="c_logs" Guid="7a3e1c90-5b2d-4f6a-8c1e-2d4b6f8a0c13" Win64="yes"><CreateFolder/></Component>
          </Directory>
          <Directory Id="PROFILESDIR" Name="profiles">
            <Component Id="c_profiles" Guid="8b4f2da1-6c3e-4a7b-9d2f-3e5c7a9b1d24" Win64="yes"><CreateFolder/></Component>
          </Directory>
        </Directory>
      </Directory>
      <Directory Id="ProgramMenuFolder">
        <!-- Raccourci « CloisonOS VPN » : composant distinct de celui de l'ancien nom
             (9c5a3eb2-…), si bien que la mise à jour retire l'ancien raccourci avec l'ancienne
             version (wixl ne connaît pas RemoveFile). -->
        <Component Id="c_shortcut_vpn" Guid="4d2e8f61-0b7a-4c39-9e15-7a6c3b8d2f40" Win64="yes">
          <Shortcut Id="gui" Name={quoteattr(PRODUCT)} Target="{ps}" Arguments="{args}"
                    WorkingDirectory="INSTALLDIR" Icon="cloisonos.ico" IconIndex="0"/>
          <RegistryValue Root="HKLM" Key="Software\\CloisonOS" Name="shortcut_vpn" Type="integer"
                         Value="1" KeyPath="yes"/>
        </Component>
      </Directory>
    </Directory>
    <!-- Dossier de données : héritage coupé, écriture réservée à SYSTEM et aux
         administrateurs (icacls de System32, lancé par le service Windows Installer). -->
    <CustomAction Id="SetIcacls" Property="ICACLS" Value="[System64Folder]icacls.exe"/>
    <CustomAction Id="LockData" Property="ICACLS" Execute="deferred" Impersonate="no"
                  ExeCommand="{acl}"/>
    <InstallExecuteSequence>
      <Custom Action="SetIcacls" Before="InstallInitialize">NOT REMOVE</Custom>
      <Custom Action="LockData" After="CreateFolders">NOT REMOVE</Custom>
    </InstallExecuteSequence>
    <Feature Id="main" Level="1">
      {"".join(f'<ComponentRef Id="{r}"/>' for r in refs)}
      <ComponentRef Id="c_logs"/><ComponentRef Id="c_profiles"/><ComponentRef Id="c_shortcut_vpn"/>
    </Feature>
  </Product>
</Wix>
"""


def make_msi(tree, name, version):
    src = os.path.join(OUT, f"{name}.wxs")
    with open(src, "w", encoding="utf-8") as f:
        f.write(wxs(tree, version))
    path = os.path.join(OUT, f"{name}.msi")
    r = subprocess.run(["wixl", "-a", "x64", "-o", path, src], capture_output=True, text=True)
    if r.returncode != 0 or not os.path.isfile(path) or "CRITICAL" in r.stderr:
        fail(f"wixl : {r.stderr.strip()}")
    return path


def make_sources(name, ts):
    """Sources correspondantes (GPLv2 de strongSwan) : dépôt, helpers, archives amont."""
    path = os.path.join(OUT, f"{name}-sources.tar.gz")
    stage = os.path.join(OUT, "sources")
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    repo = os.path.join(stage, "client-windows.tar")
    subprocess.run(["git", "archive", "--format=tar", "-o", repo, "HEAD"], check=True)
    helpers = os.path.join(stage, "helpers.tar")
    subprocess.run(["git", "-C", os.path.join(BUILD, "src", "helpers"), "archive",
                    "--format=tar", "-o", helpers, "HEAD"], check=True)
    upstream = [os.path.join(BUILD, "dl", f) for f in
                (f"strongswan-{STRONGSWAN}.tar.bz2", f"openssl-{OPENSSL}.tar.gz", f"wintun-{WINTUN}.zip")]

    def norm(ti):
        ti.uid = ti.gid = 0
        ti.uname = ti.gname = ""
        ti.mtime = ts
        ti.mode = 0o644
        return ti

    with open(path, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=ts, filename="") as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as t:
                for p in [repo, helpers] + upstream:
                    t.add(p, arcname=f"{name}-sources/{os.path.basename(p)}", filter=norm)
    shutil.rmtree(stage)
    return path


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", sys.argv[1]):
        sys.exit("usage : python3 -I scripts/package.py <version, ex. 0.0.1>")
    version = sys.argv[1]
    name = f"CloisonOS-{version}"
    ts = epoch()
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        p = os.path.join(OUT, f)
        shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)

    tree = assemble(version, name)
    for rel in ZIP_ONLY:
        shutil.copyfile(os.path.join(ROOT, rel), os.path.join(tree, rel))
    manifest(tree)
    z = make_zip(tree, name, ts)
    m = make_msi(tree, name, version)
    s = make_sources(name, ts)

    # Contenu du MSI : mêmes fichiers que l'arborescence (hors scripts propres au .zip).
    sums = os.path.join(OUT, "SHA256SUMS")
    with open(sums, "w", encoding="ascii", newline="\n") as f:
        for p in sorted([z, m, s]):
            f.write(f"{sha256(p)}  {os.path.basename(p)}\n")
    shutil.copyfile(os.path.join(tree, "MANIFEST.sha256"), os.path.join(OUT, f"{name}-MANIFEST.sha256"))
    shutil.rmtree(tree)
    os.remove(os.path.join(OUT, f"{name}.wxs"))
    print(open(sums).read(), end="")


if __name__ == "__main__":
    main()
