"""Run the C++20 host patch probe with the public engine resources only."""
import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

ENGINE = Path(__file__).resolve().parents[1]


def probe(database, films):
    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        core = ENGINE / "src/core"
        units = "blob cam16 colour curves hanatos json numeric params printing profile spectral"
        exe = work / "cine_print_probe"
        subprocess.run([os.environ.get("CXX", "c++"), "-std=c++20", "-O2", "-I", core,
                        ENGINE / "tests/cine_print_probe.cpp",
                        *(core / (unit + ".cpp") for unit in units.split()), "-o", exe], check=True)
        shutil.copytree(ENGINE / "resources", work / "engine")
        shutil.copytree(ENGINE / "resources_product/profiles", work / "engine/profiles", dirs_exist_ok=True)
        (work / "engine/neutral_print_filters.json").write_text(json.dumps(database))
        result = subprocess.check_output([exe, work / "engine", *sorted(films)], text=True)
    for line in result.splitlines():
        film, paper, *metrics = line.split()
        yield film, paper, tuple(map(float, metrics))


def calibrate(database, films):
    """Only refine colour pairs that improve both ramps. Silver has no source pair."""
    adjusted = 0
    expected = {(film, paper) for film in films for paper in database if paper.endswith("_negs")}
    for film, paper, metrics in probe(database, films):
        if paper == "kodak_2383":
            continue  # regression control only
        expected.remove((film, paper))
        m, y, mid, solved, ramp, new_ramp, held, new_held = metrics[:8]
        assert solved <= 1e-5 and 0 <= m <= 200 and 0 <= y <= 200, (film, paper)
        if films[film] is None or (solved < mid and new_ramp < ramp and new_held < held):
            database[paper]["TH-KG3"][film] = [0.0, m, y]
            adjusted += int(films[film] is not None)
    if expected:
        raise ValueError(f"Missing print calibration results: {sorted(expected)}")
    return adjusted
