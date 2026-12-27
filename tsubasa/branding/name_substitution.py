#!/usr/bin/env python3
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
"""Says Tsubasa instead of Chromium/Chrome in Chromium's interface strings.

Standalone: needs only the Chromium tree (for nothing but its files; no grit import).
Rewrites the text of <message>s in .grd/.grdp files and of <translation>s in .xtb files,
in place, leaving everything else byte for byte (no XML re-serialising). Because a
translation is keyed by a fingerprint of the English text, changing the English changes
the key: .xtb ids are remapped to the new fingerprints, and where two messages end up the
same ("Chrome …" and "Chromium …" both becoming "Tsubasa …") the duplicate is dropped.

chrome:// URLs stay as they are (ungoogled has no tsubasa:// scheme). Names that aren't the
browser's own stay too: Chrome Web Store, Chrome Root Program, Chrome Remote Desktop,
Chrome OS, "The Chromium Authors", and the Chromium project behind BEGIN_LINK_CHROMIUM.

  name_substitution.py sub <src> --backup <tar.gz>       (refuses if the backup exists)
  name_substitution.py restore <src> --backup <tar.gz>   (puts the originals back)
  name_substitution.py check <src>    (fingerprint self-test against the .xtb ids)

Run `sub` after all patches are applied, before building.
"""
import argparse
import io
import os
import re
import sys
import tarfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from xml.sax.saxutils import unescape

NAME = "Tsubasa"
IGNORE_DIRS = {"out", ".git", "chromeos", "ash", "remoting", "testdata"}

# Kept as they are: (pattern, protected form). Applied before the main replacement and undone after.
KEEP = [
    r"\b(?:Google )?Chrom(?:e|ium) Web ?[Ss]tore",
    r"\b(?:Google )?Chrome Root Program",
    r"\b(?:Google )?Chrome Remote Desktop",
    r"\bChrom(?:e|ium) ?OS\b",
    r"\bChrom(?:e|ium) Authors",
]
# Not part of a longer word, a path or identifier (chrome.identity, Chromium.app, /Chrome/);
# a sentence's full stop after it is fine.
MAIN = re.compile(r"(?<![\w/.:-])(?:Google )?Chrom(?:e|ium)(?![\w/-]|\.\w)")
KEEP_RE = re.compile("|".join(f"(?:{k})" for k in KEEP))


def replace_name(text):
    """The browser's name in a piece of plain text, with the KEEP names left alone."""
    out, pos = [], 0
    for m in KEEP_RE.finditer(text):
        out.append(MAIN.sub(NAME, text[pos:m.start()]))
        out.append(m.group(0))
        pos = m.end()
    out.append(MAIN.sub(NAME, text[pos:]))
    return "".join(out)


# --- grit's message fingerprint (tools/grit/grit/extern/{tclib,FP}.py), re-implemented ---

def _fp(text):
    import hashlib
    v = int.from_bytes(hashlib.md5(text.encode("utf-8")).digest()[:8], "big")
    return v - (1 << 64) if v & (1 << 63) else v


def message_id(text, meaning=""):
    fp = _fp(text)
    if meaning:
        fp2 = _fp(meaning)
        fp = fp2 + (fp << 1) + (1 if fp < 0 else 0)
    return str(fp & 0x7FFFFFFFFFFFFFFF)


# Tags, with quoted attribute values allowed to hold ">" (some descs do).
TAG = re.compile(r'<!--.*?-->|<(?:[^>"]|"[^"]*")*>', re.DOTALL)
PH_OPEN = re.compile(r'<ph\b[^>]*\bname="([^"]+)"[^>]*?(/?)>')


def presentable(body):
    """A <message>'s text as grit fingerprints it: placeholders as their NAME, entities decoded,
    outer whitespace and ''' markers stripped."""
    out, pos, in_ph = [], 0, 0
    for m in TAG.finditer(body):
        if not in_ph:
            out.append(unescape(body[pos:m.start()], {"&quot;": '"', "&apos;": "'"}))
        tag = m.group(0)
        ph = PH_OPEN.match(tag)
        if ph:
            if not in_ph:
                out.append(ph.group(1).upper())
            if not ph.group(2):
                in_ph += 1
        elif tag.startswith("</ph"):
            in_ph -= 1
        pos = m.end()
    out.append(unescape(body[pos:], {"&quot;": '"', "&apos;": "'"}))
    text = re.sub(r"&#(x[0-9A-Fa-f]+|\d+);",
                  lambda m: chr(int(m.group(1)[1:], 16) if m.group(1)[0] == "x" else int(m.group(1))),
                  "".join(out))
    text = text.strip()
    if text.startswith("'''"):
        text = text[3:]
    if text.endswith("'''"):
        text = text[:-3]
    return text.strip()


def rewrite_body(body):
    """Replaces the name in a message/translation body's text, not inside <ph>s or tags,
    and not the Chromium project's name in a BEGIN_LINK_CHROMIUM … END_LINK_CHROMIUM link."""
    out, pos, in_ph, in_chromium_link = [], 0, 0, False
    for m in list(TAG.finditer(body)) + [None]:
        end = m.start() if m else len(body)
        seg = body[pos:end]
        out.append(seg if in_ph or in_chromium_link else replace_name(seg))
        if not m:
            break
        tag = m.group(0)
        out.append(tag)
        ph = PH_OPEN.match(tag)
        if ph:
            if ph.group(1) == "BEGIN_LINK_CHROMIUM":
                in_chromium_link = True
            elif ph.group(1) == "END_LINK_CHROMIUM":
                in_chromium_link = False
            if not ph.group(2):
                in_ph += 1
        elif tag.startswith("</ph"):
            in_ph -= 1
        pos = m.end()
    return "".join(out)


MESSAGE = re.compile(r'(<message\b((?:[^>"]|"[^"]*")*)>)(.*?)(</message>)', re.DOTALL)
MEANING = re.compile(r'\bmeaning="([^"]*)"')
TRANSLATION = re.compile(r'(<translation id=")(\d+)("[^>]*>)(.*?)(</translation>\n?)', re.DOTALL)


def read(path):
    """A file's text with its own line endings (write_text would make them the system's)."""
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def sub_grd(path):
    """Returns (path, original, new text, {old id: new id}) or None if unchanged."""
    original = read(path)
    ids = {}

    def one(m):
        body = m.group(3)
        new = rewrite_body(body)
        if new == body:
            return m.group(0)
        mm = MEANING.search(m.group(2))
        meaning = unescape(mm.group(1)) if mm else ""
        old_id, new_id = message_id(presentable(body), meaning), message_id(presentable(new), meaning)
        if old_id != new_id:
            ids[old_id] = new_id
        return m.group(1) + new + m.group(4)

    text = MESSAGE.sub(one, original)
    return (path, original, text, ids) if text != original else None


def sub_xtb(args):
    path, idmap = args
    original = read(path)
    seen = set(re.findall(r'<translation id="(\d+)"', original)) - set(idmap)

    def one(m):
        old = m.group(2)
        new_id = idmap.get(old, old)
        if old in idmap and new_id in seen:
            return ""  # the same English message is translated already: keep one
        seen.add(new_id)
        return m.group(1) + new_id + m.group(3) + rewrite_body(m.group(4)) + m.group(5)

    text = TRANSLATION.sub(one, original)
    return (path, original, text) if text != original else None


def files(src, ext):
    for root, dirs, names in os.walk(src):
        dirs[:] = [d for d in dirs if d not in IGNORE_DIRS and not d.startswith(".")]
        for n in names:
            if n.endswith(ext) and not n.startswith("."):
                yield Path(root) / n


def substitute(src, backup):
    if backup.exists():
        sys.exit(f"{backup} exists: restore first (or delete it if the tree is fresh)")
    grds = [p for ext in (".grd", ".grdp") for p in files(src, ext)]
    with ProcessPoolExecutor() as ex:
        grd_results = [r for r in ex.map(sub_grd, grds, chunksize=32) if r]
    idmap = {}
    for _, _, _, ids in grd_results:
        idmap.update(ids)
    xtbs = list(files(src, ".xtb"))
    with ProcessPoolExecutor() as ex:
        xtb_results = [r for r in ex.map(sub_xtb, [(p, idmap) for p in xtbs], chunksize=16) if r]
    changed = [(p, o, t) for p, o, t, _ in grd_results] + xtb_results
    with tarfile.open(backup, "w:gz") as tar:
        for p, o, _ in changed:
            data = o.encode("utf-8")
            info = tarfile.TarInfo(p.relative_to(src).as_posix())
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    for p, _, t in changed:
        write(p, t)
    print(f"{NAME}: {len(grd_results)} of {len(grds)} .grd/.grdp and {len(xtb_results)} of "
          f"{len(xtbs)} .xtb files rewritten, {len(idmap)} message ids remapped; originals in {backup}")


def restore(src, backup):
    with tarfile.open(backup, "r:gz") as tar:
        tar.extractall(src, filter="data")
    backup.unlink()
    print(f"Restored the originals from {backup}")


def check(src):
    """Our fingerprint against grit's, using the ids the .xtb files already have."""
    grd = src / "chrome/app/chromium_strings.grd"
    xtb = src / "chrome/app/resources/chromium_strings_de.xtb"
    ids = set(re.findall(r'<translation id="(\d+)"', xtb.read_text(encoding="utf-8")))
    total = hit = 0
    for m in MESSAGE.finditer(grd.read_text(encoding="utf-8")):
        if 'translateable="false"' in m.group(2):
            continue
        mm = MEANING.search(m.group(2))
        total += 1
        hit += message_id(presentable(m.group(3)), unescape(mm.group(1)) if mm else "") in ids
    print(f"fingerprints: {hit}/{total} of {grd.name}'s messages found in {xtb.name}")
    for a, b in [("Chromium is up to date", "Tsubasa is up to date"),
                 ("Get Chrome Web Store apps", "Get Chrome Web Store apps"),
                 ("Open chrome://settings in Chrome", "Open chrome://settings in Tsubasa"),
                 ("Google Chrome and ChromeOS", "Tsubasa and ChromeOS"),
                 ("The Chromium Authors", "The Chromium Authors"),
                 ("protection built into Chromium.", "protection built into Tsubasa."),
                 ("Restart to update &Chromium OS", "Restart to update &Chromium OS"),
                 ("chrome.identity and Chromium.app", "chrome.identity and Chromium.app")]:
        assert replace_name(a) == b, (a, replace_name(a), b)
    print("replacement rules: ok")
    return hit == total


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("action", choices=["sub", "restore", "check"])
    ap.add_argument("src", type=Path)
    ap.add_argument("--backup", type=Path)
    a = ap.parse_args()
    if not (a.src / "chrome/app/chromium_strings.grd").exists():
        sys.exit(f"{a.src} isn't a Chromium src tree")
    if a.action == "check":
        sys.exit(0 if check(a.src) else 1)
    if not a.backup:
        sys.exit("--backup is required")
    if a.action == "restore":
        restore(a.src, a.backup)
        return
    if not check(a.src):
        sys.exit("fingerprints don't match grit's: not rewriting")
    substitute(a.src, a.backup)


if __name__ == "__main__":
    main()
