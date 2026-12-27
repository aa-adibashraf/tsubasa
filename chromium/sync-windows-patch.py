"""Brings chromium/patches/tsubasa/windows-host.patch up to date with a Chromium tree it's applied to:
the files the patch creates are taken whole from the tree; a file it changes, with a
`<file>.tsubasa-base` copy beside it (the file before this patch, made with `--save-base` before
editing), gets its section rebuilt as the tree's file against that copy. Other sections stay.

    python chromium/sync-windows-patch.py <src> --save-base <file>...   copy files before editing
    python chromium/sync-windows-patch.py <src>                          rewrite the patch

Files with a base copy, and new `chrome/browser/tsubasa/*_win.*` files, are appended.
"""

import difflib
import re
import shutil
import sys
from pathlib import Path

PATCH = Path(__file__).resolve().parent / 'patches' / 'tsubasa' / 'windows-host.patch'


def sections(text):
    """[(path, created, body lines)] in order."""
    out = []
    for chunk in re.split(r'(?m)^(?=Index: )', text):
        if not chunk.strip():
            continue
        m = re.match(r'Index: src/(\S+)\n', chunk)
        out.append((m.group(1), '\n--- /dev/null\n' in chunk, chunk))
    return out


BASES = '.tsubasa-base-files'


def based(src):
    """The files with a base copy (listed by --save-base: the tree is too big to search)."""
    f = src / BASES
    return [l.strip() for l in f.read_text(encoding='utf-8').splitlines() if l.strip()] if f.exists() else []


def diff(path, before, after):
    a = before.splitlines(keepends=True)
    b = after.splitlines(keepends=True)
    body = ''.join(difflib.unified_diff(a, b, f'src.orig/{path}', f'src/{path}', n=3))
    return f'Index: src/{path}\n{"=" * 67}\n' + body


def created(path, after):
    lines = after.splitlines(keepends=True)
    body = ''.join('+' + l for l in lines)
    if lines and not lines[-1].endswith('\n'):
        body += '\n\\ No newline at end of file\n'
    return f'Index: src/{path}\n{"=" * 67}\n--- /dev/null\n+++ src/{path}\n@@ -0,0 +1,{len(lines)} @@\n' + body


def main():
    src = Path(sys.argv[1])
    if len(sys.argv) > 2 and sys.argv[2] == '--save-base':
        listed = set(based(src))
        for f in sys.argv[3:]:
            shutil.copy2(src / f, src / (f + '.tsubasa-base'))
            listed.add(f)
        (src / BASES).write_text(''.join(f + '\n' for f in sorted(listed)), encoding='utf-8')
        return
    have = sections(PATCH.read_text(encoding='utf-8'))
    paths = [p for p, _, _ in have]
    extra = based(src)
    out = []
    for path, new, chunk in have:
        after = (src / path).read_text(encoding='utf-8')
        if new:
            out.append(created(path, after))
            continue
        base = src / (path + '.tsubasa-base')
        if base.exists():
            out.append(diff(path, base.read_text(encoding='utf-8'), after))
        else:
            out.append(chunk)
    for path in extra:
        if path not in paths:
            base = (src / (path + '.tsubasa-base')).read_text(encoding='utf-8')
            out.append(diff(path, base, (src / path).read_text(encoding='utf-8')))
    # Tsubasa's own Windows files, new since the patch was last made.
    for f in sorted((src / 'chrome/browser/tsubasa').glob('*_win.*')):
        path = f.relative_to(src).as_posix()
        if path not in paths and f.suffix in ('.cc', '.h'):
            out.append(created(path, f.read_text(encoding='utf-8')))
    PATCH.write_text(''.join(o if o.endswith('\n') else o + '\n' for o in out), encoding='utf-8', newline='\n')
    print(f'{PATCH.name}: {len(out)} files')


if __name__ == '__main__':
    main()
