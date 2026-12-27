"""Runs ungoogled-chromium-windows' build.py as it is, with one change: the source tarball's
symbolic links (ChromeOS and Android trees, test data, node tooling, other projects' bundled
toolchains, none of which a Windows build reads) can't be made without Developer Mode or an
administrator, and 7-Zip then ends with status 2 although every file is out. That status is a
warning here, and a tree already unpacked by an earlier run is used again instead of unpacking
the 2 GB archive a second time.

    python ungoogled-build-win.py <ungoogled-chromium-windows dir> [build.py arguments]
"""

import os
import runpy
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
root = Path(sys.argv[1]).resolve()
sys.argv = [str(root / 'build.py')] + sys.argv[2:]
sys.path.insert(0, str(root / 'ungoogled-chromium' / 'utils'))
os.chdir(root)

import _extraction  # noqa: E402  (build.py's own copy, the same module object it imports)
from _common import get_logger  # noqa: E402


def _extract_tar_with_7z(binary, archive_path, output_dir, relative_to):
    unpacked = output_dir / relative_to if relative_to is not None else None
    if (output_dir / 'BUILD.gn').exists() and (output_dir / 'chrome').is_dir() and not (unpacked and unpacked.exists()):
        # Unpacked and moved into place by an earlier run.
        get_logger().info('Using the tree already in %s', output_dir)
        return
    if unpacked is not None and (unpacked / 'BUILD.gn').exists() and (unpacked / 'chrome').is_dir():
        get_logger().info('Using the tree an earlier run unpacked: %s', unpacked)
    else:
        if unpacked is not None and unpacked.exists():
            get_logger().error('Temporary unpacking directory already exists: %s', unpacked)
            raise FileExistsError()
        cmd1 = (binary, 'x', str(archive_path), '-so')
        cmd2 = (binary, 'x', '-si', '-snld', '-aoa', '-ttar', f'-o{output_dir}')
        proc1 = subprocess.Popen(cmd1, stdout=subprocess.PIPE)
        proc2 = subprocess.Popen(cmd2, stdin=proc1.stdout, stdout=subprocess.DEVNULL)
        proc1.stdout.close()
        proc2.communicate()
        proc1.wait()
        if proc1.returncode != 0 or proc2.returncode not in (0, 2):
            get_logger().error('7z returned %s / %s', proc1.returncode, proc2.returncode)
            raise ChildProcessError()
        if proc2.returncode == 2:
            get_logger().warning('7z: some symbolic links were not made (Windows needs Developer Mode or '
                                 'an administrator for them); every file is out')
    _extraction._process_relative_to(output_dir, relative_to)


_extraction._extract_tar_with_7z = _extract_tar_with_7z

# Tsubasa's patches go on after the domain substitution, as on macOS (their context has the
# substituted domains): TSUBASA_PATCHES is a folder with a quilt series and its patches.
import domain_substitution  # noqa: E402
import patches as _patches  # noqa: E402

_substitute = domain_substitution.apply_substitution


def _substitute_then_tsubasa(regex_path, files_path, source_tree, cache):
    _substitute(regex_path, files_path, source_tree, cache)
    tp = os.environ.get('TSUBASA_PATCHES')
    if tp:
        get_logger().info("Applying Tsubasa's patches after the substitution")
        _patches.apply_patches(_patches.generate_patches_from_series(Path(tp), resolve=True), Path(source_tree),
                               patch_bin_path=Path(source_tree) / 'third_party' / 'git' / 'usr' / 'bin' / 'patch.exe')
        _brand(Path(source_tree))


def _brand(src):
    """Tsubasa's icons and its name in the interface's text (tsubasa/branding), over the patches."""
    branding = REPO / 'tsubasa' / 'branding'
    import shutil
    for line in (branding / 'resources.txt').read_text(encoding='utf-8').splitlines():
        if line.strip() and not line.startswith('#'):
            what, to = line.split()
            if (src / to).exists():
                shutil.copyfile(branding / 'out' / what, src / to)
    get_logger().info("Tsubasa's name in the interface's text")
    subprocess.run([sys.executable, '-I', str(branding / 'name_substitution.py'), 'sub', str(src),
                    '--backup', str(src.parent / 'namesubs.tar.gz')], check=True)


domain_substitution.apply_substitution = _substitute_then_tsubasa

# Every compiling step of build.py (gn's bootstrap, bindgen, Crubit's cargo build, ninja) runs
# through a cmd.exe with Visual Studio's environment. TSUBASA_PREPARE_ONLY=1 stops before the first
# of them: the source is downloaded, pruned, patched and substituted, nothing compiled. A later run
# with --ci resumes from there; ninja then runs without --ci's 3.5-hour limit.
_run = subprocess.run


def _gn_for_metagen():
    """V8's metagen runs `gn desc` and looks for gn in buildtools/win or on PATH; ungoogled prunes
    the prebuilt one and bootstraps its own into out/Default: put that where metagen looks."""
    src = root / 'build' / 'src'
    built = src / 'out' / 'Default' / 'gn.exe'
    want = src / 'buildtools' / 'win' / 'gn.exe'
    if built.exists() and (not want.exists() or want.stat().st_mtime < built.stat().st_mtime):
        want.parent.mkdir(parents=True, exist_ok=True)
        import shutil
        shutil.copy2(built, want)


def _guarded_run(args, *rest, **kwargs):
    if isinstance(args, (tuple, list)) and tuple(args[:2]) == ('cmd.exe', '/k'):
        _gn_for_metagen()
        if os.environ.get('TSUBASA_PREPARE_ONLY') == '1':
            line = (kwargs.get('input') or '').splitlines()
            what = line[-2] if len(line) >= 2 else ''
            get_logger().info('Prepared: stopping before the first compiling step (%s)', what[:160])
            sys.exit(0)
        kwargs.pop('timeout', None)
        global _in_run
        _in_run = True
        try:
            return _run(args, *rest, **kwargs)
        finally:
            _in_run = False
    return _run(args, *rest, **kwargs)


# subprocess.run makes a Popen of its own; ninja (--ci) is the one build.py makes itself.
_in_run = False


class _GuardedPopen(subprocess.Popen):
    """build.py --ci runs ninja through Popen(cmd.exe) and kills it after 3.5 hours: no limit here,
    and nothing compiling while preparing."""

    def __init__(self, args, *rest, **kwargs):
        self._tsubasa_build = isinstance(args, (tuple, list)) and tuple(args[:2]) == ('cmd.exe', '/k')
        if self._tsubasa_build:
            _gn_for_metagen()
        if self._tsubasa_build and os.environ.get('TSUBASA_PREPARE_ONLY') == '1':
            get_logger().info('Prepared: stopping before the first compiling step')
            sys.exit(0)
        if self._tsubasa_build and not _in_run and os.environ.get('TSUBASA_STOP_BEFORE_NINJA') == '1':
            # gn, bindgen and Crubit are built and out/Default is ready for a ninja of one's own.
            get_logger().info('Ready: stopping before ninja')
            sys.exit(0)
        super().__init__(args, *rest, **kwargs)

    def wait(self, timeout=None):
        return super().wait(None if self._tsubasa_build else timeout)


subprocess.run = _guarded_run
subprocess.Popen = _GuardedPopen
runpy.run_path(str(root / 'build.py'), run_name='__main__')
