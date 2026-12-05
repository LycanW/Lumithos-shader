"""Offline include/entry validation and GLSL compile smoke tests for all worlds.

Requires glslangValidator on PATH. This checks source compilation, not Iris
runtime bindings or dimension transitions. Output goes to the supplied temp dir.
"""
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path
import argparse
import importlib.util
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1] / "shaders"
STAGES = {".csh": "comp", ".vsh": "vert", ".fsh": "frag", ".gsh": "geom"}


@lru_cache(None)
def expand(path):
    return re.sub(
        r'^[ \t]*#include[ \t]+"([^"]+)"[ \t]*$',
        lambda m: expand((ROOT / m[1][1:]) if m[1].startswith("/") else path.parent / m[1]),
        path.read_text(encoding="utf-8-sig"),
        flags=re.M,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compare-ref", help="Optional git ref for checking the entry-point-only refactor")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location("dimension_entries", Path(__file__).with_name("generate_dimension_entries.py"))
    generator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(generator)
    for path, text in generator.generated().items():
        assert path.read_text(encoding="utf-8") == text, f"Stale generated file: {path}"
    for folder in ("nether", "end"):
        expected = set(generator.entries()) - generator.OMITTED
        actual = {p.name for p in (ROOT / folder).iterdir() if p.suffix in STAGES}
        assert expected == actual, (folder, expected ^ actual)
    if args.compare_ref:
        changed = []
        for name, (body, _) in generator.entries().items():
            if name in generator.ALIASES:
                continue
            previous = subprocess.check_output(
                ["git", "show", f"{args.compare_ref}:shaders/{name}"],
                cwd=ROOT.parent).decode("utf-8-sig").replace("\r\n", "\n").split("\n", 1)[1]
            current = (ROOT / "program/passes" / (body + ".glsl")).read_text(encoding="utf-8")
            if previous != current:
                changed.append(name)
        assert set(changed) == {"deferred13.csh", "prepare5.csh"}, changed
        print("Shared bodies match baseline except the two intentional environment/hand-light integrations")
    sources = [p for p in ROOT.rglob("*") if p.suffix in {*STAGES, ".glsl"}]
    names = sorted(set().union(*(set(re.findall(r"\bMC_RENDER_STAGE_\w+\b", p.read_text(encoding="utf-8-sig"))) for p in sources)))
    defines = "\n".join(f"#define {name} {i + 1}" for i, name in enumerate(names))
    defines += "\n#define MC_VERSION 260300\n#define IRIS_VERSION 11200\n#define MC_HAND_DEPTH 0.125\n"
    entries = [p for folder in ("", "nether", "end") for p in (ROOT / folder).iterdir() if p.suffix in STAGES]
    # Syntax-check every stage, then cover the alternate feature branches.
    tasks = [(p, "default") for p in entries]
    important = {"gbuffers_terrain.fsh", "gbuffers_water.fsh", "prepare3.csh",
                 "deferred.csh", "deferred2.csh", "deferred13.csh",
                 "composite.csh", "composite_d.csh", "final.fsh"}
    tasks += [(p, mode) for p in entries if p.name in important
              for mode in ("minimal", "debug", "blocky")]

    def compile_stage(task):
        path, mode = task
        text = expand(path)
        assert len(re.findall(r"(?m)^#version\b", text)) == 1, path
        if mode == "minimal":
            text = re.sub(r"(?m)^#define (?:SPECULAR_REFLECTIONS|ENTITY_REFLECTIONS|TAA_ENABLED|VOLUMETRIC_CLOUDS|BLOCK_PARALLAX)\s*$",
                          "", text)
        elif mode == "debug":
            text = re.sub(r"(?m)^#define DEBUG_VIEW 0\b.*$", "#define DEBUG_VIEW 1", text)
        elif mode == "blocky":
            text = re.sub(r"(?m)^#define CLOUD_MODE 1\b.*$", "#define CLOUD_MODE 0", text)
        version, body = text.split("\n", 1)
        target = args.output / (path.relative_to(ROOT).as_posix().replace("/", "_") + "-" + mode + "." + STAGES[path.suffix])
        target.write_text(version + "\n" + defines + "\n" + body, encoding="utf-8")
        result = subprocess.run(["glslangValidator", "-S", STAGES[path.suffix], str(target)], capture_output=True, text=True)
        return str(path.relative_to(ROOT)) + ":" + mode, result.returncode, result.stdout + result.stderr

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(compile_stage, tasks))
    failures = [r for r in results if r[1]]
    for name, _, log in failures:
        print(name, log)
    print(f"Compiled {len(results) - len(failures)}/{len(results)} stages/variants; entry manifests match")
    raise SystemExit(bool(failures))


if __name__ == "__main__":
    main()
