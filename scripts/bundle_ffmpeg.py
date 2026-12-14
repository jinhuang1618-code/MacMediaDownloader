#!/usr/bin/env python3
"""Bundle /opt/homebrew/bin/ffmpeg and its non-system dylibs into a self-contained directory."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path


def run(cmd: list[str]) -> str:
    res = subprocess.run(cmd, check=True, capture_output=True, text=True)
    return res.stdout


def parse_deps(macho_path: Path) -> list[str]:
    out = run(["otool", "-L", str(macho_path)])
    deps: list[str] = []
    for line in out.splitlines()[1:]:
        line = line.strip()
        if not line:
            continue
        dep_path = line.split(" (", 1)[0].strip()
        if dep_path == str(macho_path):
            continue
        if dep_path.startswith("/System/") or dep_path.startswith("/usr/lib/"):
            continue
        deps.append(dep_path)
    return deps


def resolve_dep_path(dep: str, parent_dir: Path) -> Path:
    if dep.startswith("@loader_path/"):
        return (parent_dir / dep[len("@loader_path/") :]).resolve()
    if dep.startswith("@executable_path/"):
        return (parent_dir / dep[len("@executable_path/") :]).resolve()
    if dep.startswith("@rpath/"):
        rel = dep[len("@rpath/") :]
        for base in [parent_dir, Path("/opt/homebrew/lib"), Path("/usr/local/lib")]:
            cand = (base / rel).resolve()
            if cand.exists():
                return cand
    return Path(dep).resolve()


def main() -> int:
    src_ffmpeg = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/opt/homebrew/bin/ffmpeg")
    out_bin_dir = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("Resources/bin")
    out_lib_dir = out_bin_dir / "lib"

    if not src_ffmpeg.exists():
        print(f"Error: ffmpeg not found at {src_ffmpeg}", file=sys.stderr)
        return 1

    out_bin_dir.mkdir(parents=True, exist_ok=True)
    if out_lib_dir.exists():
        shutil.rmtree(out_lib_dir)
    out_lib_dir.mkdir(parents=True, exist_ok=True)

    dst_ffmpeg = out_bin_dir / "ffmpeg"
    shutil.copy2(src_ffmpeg.resolve(), dst_ffmpeg)
    os.chmod(dst_ffmpeg, 0o755)

    # BFS over all non-system dylibs
    queue: list[tuple[Path, Path]] = [(src_ffmpeg.resolve(), dst_ffmpeg)]
    copied_libs: dict[str, Path] = {}  # basename -> copied path

    while queue:
        orig_path, local_path = queue.pop(0)
        raw_deps = parse_deps(orig_path)
        for dep in raw_deps:
            resolved = resolve_dep_path(dep, orig_path.parent)
            if not resolved.exists():
                print(f"Warning: unresolved dep {dep} for {orig_path}", file=sys.stderr)
                continue
            lib_name = resolved.name
            if lib_name not in copied_libs:
                target_lib = out_lib_dir / lib_name
                shutil.copy2(resolved, target_lib)
                os.chmod(target_lib, 0o755)
                copied_libs[lib_name] = target_lib
                queue.append((resolved, target_lib))

    # Rewrite install names in ffmpeg -> @loader_path/lib/<name>
    for dep in parse_deps(dst_ffmpeg):
        resolved = resolve_dep_path(dep, src_ffmpeg.resolve().parent)
        lib_name = resolved.name
        if lib_name in copied_libs:
            run(["install_name_tool", "-change", dep, f"@loader_path/lib/{lib_name}", str(dst_ffmpeg)])

    # Rewrite id and deps in each copied dylib -> @loader_path/<name>
    for lib_name, lib_path in copied_libs.items():
        run(["install_name_tool", "-id", f"@loader_path/{lib_name}", str(lib_path)])
        for dep in parse_deps(lib_path):
            dep_name = Path(dep).name
            if dep_name in copied_libs:
                run(["install_name_tool", "-change", dep, f"@loader_path/{dep_name}", str(lib_path)])

    # Re-sign all dylibs and ffmpeg with ad-hoc signature
    for lib_path in copied_libs.values():
        run(["codesign", "--force", "--sign", "-", str(lib_path)])
    run(["codesign", "--force", "--sign", "-", str(dst_ffmpeg)])

    print(f"Bundled standalone ffmpeg + {len(copied_libs)} dylibs into {out_bin_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
