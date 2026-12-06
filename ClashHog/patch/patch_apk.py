#!/usr/bin/env python3
"""Inject crhelper into a game APK.

Steps: apktool decode -> add lib/arm64-v8a/libcrhelper.so -> call Overlay.start(this) from the launcher
activity's onCreate -> apktool build -> add crhelper.dex as the next classesN.dex -> zipalign -> sign.
Split APKs given with --split are re-signed with the same key (install all with adb install-multiple).

Tools needed on PATH: apktool, zipalign, apksigner, keytool (from JDK).
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile

ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
HOOK = "    invoke-static {p0}, Lcom/crhelper/Overlay;->start(Landroid/app/Activity;)V\n"


def run(cmd):
    print("+", " ".join(cmd))
    subprocess.run(cmd, check=True)


def launcher_activity(manifest_path):
    root = ET.parse(manifest_path).getroot()
    package = root.get("package", "")
    app = root.find("application")
    if app is None:
        sys.exit("manifest has no <application>")

    def is_launcher(node):
        for f in node.findall("intent-filter"):
            actions = {a.get(ANDROID_NS + "name") for a in f.findall("action")}
            cats = {c.get(ANDROID_NS + "name") for c in f.findall("category")}
            if "android.intent.action.MAIN" in actions and "android.intent.category.LAUNCHER" in cats:
                return True
        return False

    for node in list(app.findall("activity")) + list(app.findall("activity-alias")):
        if is_launcher(node):
            name = node.get(ANDROID_NS + "targetActivity") or node.get(ANDROID_NS + "name")
            if name.startswith("."):
                name = package + name
            elif "." not in name:
                name = package + "." + name
            return name
    sys.exit("no MAIN/LAUNCHER activity in manifest")


def find_smali(work, class_name):
    rel = class_name.replace(".", "/") + ".smali"
    for d in sorted(os.listdir(work)):
        if d.startswith("smali"):
            p = os.path.join(work, d, rel)
            if os.path.isfile(p):
                return p
    sys.exit("smali for %s not found" % class_name)


def patch_on_create(smali_path):
    """Insert the hook after super.onCreate(Bundle). Adds onCreate if the class has none."""
    src = open(smali_path, encoding="utf-8").read()
    if "Lcom/crhelper/Overlay;->start" in src:
        print("already patched:", smali_path)
        return
    m = re.search(r"\.method[^\n]*\bonCreate\(Landroid/os/Bundle;\)V\n(.*?)\.end method", src, re.S)
    if m:
        body = m.group(1)
        sup = re.search(r"invoke-super[^\n]*->onCreate\(Landroid/os/Bundle;\)V\n", body)
        if not sup:
            sys.exit("onCreate found but no super.onCreate call; patch by hand")
        at = m.start(1) + sup.end()
        src = src[:at] + "\n" + HOOK + src[at:]
    else:
        sup_cls = re.search(r"^\.super (L[^;]+;)", src, re.M).group(1)
        src += (
            "\n.method protected onCreate(Landroid/os/Bundle;)V\n"
            "    .locals 0\n"
            "    invoke-super {p0, p1}, %s->onCreate(Landroid/os/Bundle;)V\n" % sup_cls
            + HOOK + "    return-void\n.end method\n"
        )
    open(smali_path, "w", encoding="utf-8").write(src)
    print("patched:", smali_path)


def next_dex_name(apk):
    with zipfile.ZipFile(apk) as z:
        names = set(z.namelist())
    n = 2
    while "classes%d.dex" % n in names:
        n += 1
    return "classes%d.dex" % n


def ensure_key(keystore):
    if os.path.exists(keystore):
        return
    run(["keytool", "-genkeypair", "-keystore", keystore, "-storepass", "android", "-keypass", "android",
         "-alias", "crhelper", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
         "-dname", "CN=crhelper"])


def align_and_sign(src, dst, keystore):
    aligned = dst + ".aligned"
    try:
        run(["zipalign", "-f", "-P", "16", "4", src, aligned])
    except subprocess.CalledProcessError:
        run(["zipalign", "-f", "-p", "4", src, aligned])
    run(["apksigner", "sign", "--ks", keystore, "--ks-pass", "pass:android", "--ks-key-alias", "crhelper",
         "--out", dst, aligned])
    os.remove(aligned)
    run(["apksigner", "verify", dst])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("apk", help="base APK of the game")
    ap.add_argument("--so", required=True, help="built libcrhelper.so (arm64-v8a)")
    ap.add_argument("--dex", required=True, help="crhelper.dex built from java/")
    ap.add_argument("--split", action="append", default=[], help="split APK to re-sign (repeatable)")
    ap.add_argument("--out", default="out", help="output directory")
    ap.add_argument("--keystore", default="crhelper.jks")
    a = ap.parse_args()

    os.makedirs(a.out, exist_ok=True)
    work = os.path.join(a.out, "work")
    if os.path.exists(work):
        shutil.rmtree(work)
    run(["apktool", "d", "-f", "-o", work, a.apk])

    lib_dir = os.path.join(work, "lib", "arm64-v8a")
    os.makedirs(lib_dir, exist_ok=True)
    shutil.copy(a.so, os.path.join(lib_dir, "libcrhelper.so"))

    activity = launcher_activity(os.path.join(work, "AndroidManifest.xml"))
    print("launcher activity:", activity)
    patch_on_create(find_smali(work, activity))

    unsigned = os.path.join(a.out, "unsigned.apk")
    run(["apktool", "b", "-o", unsigned, work])
    dex_name = next_dex_name(unsigned)
    with zipfile.ZipFile(unsigned, "a", compression=zipfile.ZIP_DEFLATED) as z:
        z.write(a.dex, dex_name)
    print("added", dex_name)

    ensure_key(a.keystore)
    align_and_sign(unsigned, os.path.join(a.out, "base-crhelper.apk"), a.keystore)
    for s in a.split:
        align_and_sign(s, os.path.join(a.out, os.path.basename(s)), a.keystore)
    print("\ninstall:  adb install-multiple", os.path.join(a.out, "base-crhelper.apk"),
          " ".join(os.path.join(a.out, os.path.basename(s)) for s in a.split))


if __name__ == "__main__":
    main()
