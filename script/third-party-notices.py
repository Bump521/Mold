#!/usr/bin/env python3
"""Writes THIRD-PARTY-NOTICES.txt: the licenses of everything inside mold-rust.

Run it after changing engine/rust/Cargo.lock:  python3 script/third-party-notices.py
Needs the crates to be downloaded already (engine/build.sh does that).
"""
import json, os, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "engine/rust/Cargo.toml"
LICENSES = ROOT / "script/licenses"  # texts that the crates refer to but don't include
env = dict(os.environ)
cargo = "cargo"
private = ROOT / "engine/.rust"
if (private / "cargo/bin/cargo").exists():
    env |= {"RUSTUP_HOME": str(private / "rustup"), "CARGO_HOME": str(private / "cargo")}
    cargo = str(private / "cargo/bin/cargo")


def run(*arguments):
    return subprocess.run([cargo, *arguments, "--locked", "--offline", "--manifest-path", str(MANIFEST)],
                          env=env, check=True, capture_output=True, text=True).stdout


tree = run("tree", "-e", "normal", "--prefix", "none", "-f", "{p}", "--target", "aarch64-apple-darwin")
shipped = {tuple(line.split()[:2]) for line in tree.splitlines() if line and "(proc-macro)" not in line}
packages = [p for p in json.loads(run("metadata", "--format-version", "1", "--filter-platform", "aarch64-apple-darwin"))["packages"]
            if (p["name"], "v" + p["version"]) in shipped and p["name"] != "mold-rust"]


def texts(package):
    folder = Path(package["manifest_path"]).parent
    found = [f for f in sorted(folder.rglob("*")) if f.is_file() and
             re.match(r"(LICEN[CS]E|COPYING|NOTICE|UNLICENSE)", f.name, re.I) and
             f.suffix.lower() not in {".rs", ".toml", ".json"}]
    # Where the author offers a choice that includes MIT, Mold uses the code under MIT.
    names = [f.name.upper() for f in found]
    if any("MIT" in n for n in names) and re.search(r"\bOR\b|/", package["license"] or ""):
        found = [f for f in found if not re.search(r"APACHE|ZLIB|UNLICENSE|BOOST|0BSD|BSL|CC0", f.name.upper())]
    # zstd is offered under BSD or GPL-2.0. Mold uses it under BSD.
    if package["name"] == "zstd-sys":
        found = [f for f in found if f.name != "COPYING"]
    result = [f.read_text(errors="replace").strip() for f in found]
    extra = LICENSES / f"{package['name']}.txt"
    return result + ([extra.read_text().strip()] if extra.exists() else [])


groups, missing = {}, []
for package in sorted(packages, key=lambda p: (p["name"], p["version"])):
    found = texts(package)
    if not found:
        missing.append(package["name"])
    for text in found:
        groups.setdefault(text, []).append(f"{package['name']} {package['version']}")
if missing:
    sys.exit("No license text for: " + ", ".join(missing) + f". Add it to {LICENSES}/<crate>.txt")

rule = "=" * 78
out = [(LICENSES / "header.txt").read_text().strip(), "", rule, "Components", rule, ""]
for package in sorted(packages, key=lambda p: (p["name"], p["version"])):
    out.append(f"{package['name']} {package['version']}  ({package['license']})")
    if package["repository"]:
        out.append(f"    {package['repository']}")
for name in ["rust-standard-library.txt", "lgpl-3.0.txt", "gpl-3.0.txt"]:
    title, _, body = (LICENSES / name).read_text().strip().partition("\n")
    groups.setdefault(body.strip(), []).insert(0, title)
for text, users in groups.items():
    out += ["", rule, *re.findall(r".{1,78}(?:, |$)", ", ".join(dict.fromkeys(users))), rule, "", text]
(ROOT / "THIRD-PARTY-NOTICES.txt").write_text("\n".join(out) + "\n")
print(f"{len(packages)} components, {len(groups)} license texts")
