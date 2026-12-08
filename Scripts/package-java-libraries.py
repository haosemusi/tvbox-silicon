#!/usr/bin/env python3
"""Stage Java source dependencies for the desktop or embedded host."""

import argparse
from pathlib import Path
import shutil
import tempfile
from zipfile import ZipFile


def package_library(source: Path, target: Path, embedded: bool) -> None:
    android_sdk = source.name == "android-4.1.1.4.jar"
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=f".{target.name}.") as temporary:
        staged = Path(temporary) / target.name
        if embedded or android_sdk:
            with ZipFile(source) as archive, ZipFile(staged, "w") as result:
                for entry in archive.infolist():
                    name = entry.filename
                    # The host's Resources stub supplies Android system lookups. Keep the classes
                    # and assets, and leave every plugin's own archive untouched.
                    if android_sdk and (name.startswith("res/") or name == "resources.arsc"):
                        continue
                    # The embedded host provides desktop JNI bindings statically and emulates Android .so files.
                    if embedded and (name.startswith("natives/") or name.endswith((".dylib", ".jnilib", ".dll"))):
                        continue
                    if embedded and name.endswith(".so") and not name.startswith("android/"):
                        continue
                    result.writestr(entry, archive.read(entry))
        else:
            shutil.copyfile(source, staged)
        staged.chmod(0o644)
        # Keep the previous archive usable while an existing session still has it open.
        staged.replace(target)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--embedded", action="store_true")
    args = parser.parse_args()
    sources = {source.name: source for source in args.source.glob("*.jar")}
    if not sources:
        parser.error(f"no JAR libraries in {args.source}")

    args.destination.mkdir(parents=True, exist_ok=True)
    for name, source in sources.items():
        package_library(source, args.destination / name, args.embedded)
    if args.embedded:
        for stale in args.destination.glob("*.jar"):
            if stale.name not in sources:
                stale.unlink()


if __name__ == "__main__":
    main()
