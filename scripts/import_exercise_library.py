#!/usr/bin/env python3
"""Import the complete hasaneyldrm/exercises-dataset catalog and media for FitRelay.

Upstream: https://github.com/hasaneyldrm/exercises-dataset
- Structured metadata & multilingual (zh) instructions: MIT License
- Exercise thumbnails & animation GIFs (180x180): © Gym visual (gymvisual.com),
  used here for personal learning with attribution preserved.

Each exercise is stored locally as two compact WebP files:
- `<stem>_thumb.webp`: lightweight static cover thumbnail for fast list scrolling
  and paused / reduced-motion preview states.
- `<stem>_anim.webp`: lossy animated WebP converted via `gif2webp` (~65-70%
  smaller than raw GIF while preserving full looping motion in Flutter).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import re
import shutil
import subprocess
import tarfile
import tempfile
import time
import urllib.request
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "mobile" / "assets" / "exercise_library"
GENERATED_DART = (
    ROOT / "mobile" / "lib" / "models" / "exercise_catalog_data.g.dart"
)

UPSTREAM_REPOSITORY = "https://github.com/hasaneyldrm/exercises-dataset"
UPSTREAM_REF = "7455efae41b330c265e7cd4b78dfa848e7ce5ebd"
RAW_ROOT = (
    "https://raw.githubusercontent.com/hasaneyldrm/exercises-dataset/"
    f"{UPSTREAM_REF}"
)
ARCHIVE_URL = f"{UPSTREAM_REPOSITORY}/archive/{UPSTREAM_REF}.tar.gz"
DATA_URL = f"{RAW_ROOT}/data/exercises.json"

THUMB_SUFFIX = "_thumb.webp"
ANIM_SUFFIX = "_anim.webp"
THUMB_QUALITY = 80
ANIM_QUALITY = 65

# The 12 curated chest entries keep reviewed Chinese names, cues, and stable
# slugs in exercise_catalog.dart while upgrading their media to exercises-dataset.
CURATED_ASSETS = {
    "0577": "leverage-chest-press",
    "0596": "butterfly",
    "1299": "leverage-incline-chest-press",
    "0289": "dumbbell-bench-press",
    "0314": "incline-dumbbell-press",
    "0308": "dumbbell-flyes",
    "0025": "barbell-bench-press---medium-grip",
    "0047": "barbell-incline-bench-press---medium-grip",
    "0033": "decline-barbell-bench-press",
    "0662": "pushups",
    "0493": "incline-push-up",
    "0279": "push-ups-with-feet-elevated",
}

TARGET_MUSCLE_LABELS = {
    "pectorals": "胸部",
    "lats": "背部",
    "upper back": "背部",
    "traps": "背部",
    "spine": "背部",
    "quads": "腿部",
    "hamstrings": "腿部",
    "glutes": "腿部",
    "calves": "腿部",
    "adductors": "腿部",
    "abductors": "腿部",
    "delts": "肩部",
    "biceps": "二头",
    "triceps": "三头",
    "abs": "核心",
    "serratus anterior": "核心",
    "forearms": "前臂",
    "levator scapulae": "颈部",
    "cardiovascular system": "有氧",
}

BODY_PART_FALLBACK_LABELS = {
    "chest": "胸部",
    "back": "背部",
    "upper legs": "腿部",
    "lower legs": "腿部",
    "shoulders": "肩部",
    "upper arms": "二头",
    "lower arms": "前臂",
    "waist": "核心",
    "neck": "颈部",
    "cardio": "有氧",
}

EQUIPMENT_ENUMS = {
    "assisted": "machine",
    "band": "bands",
    "barbell": "barbell",
    "body weight": "bodyweight",
    "bosu ball": "exerciseBall",
    "cable": "cable",
    "dumbbell": "dumbbell",
    "elliptical machine": "cardio",
    "ez barbell": "ezBar",
    "hammer": "other",
    "kettlebell": "kettlebell",
    "leverage machine": "machine",
    "medicine ball": "medicineBall",
    "olympic barbell": "barbell",
    "resistance band": "bands",
    "roller": "foamRoller",
    "rope": "cable",
    "skierg machine": "cardio",
    "sled machine": "machine",
    "smith machine": "machine",
    "stability ball": "exerciseBall",
    "stationary bike": "cardio",
    "stepmill machine": "cardio",
    "tire": "other",
    "trap bar": "barbell",
    "upper body ergometer": "cardio",
    "weighted": "bodyweight",
    "wheel roller": "foamRoller",
}

CARDIO_EQUIPMENT = {
    "elliptical machine",
    "stationary bike",
    "stepmill machine",
    "skierg machine",
    "upper body ergometer",
}

CATEGORY_DEFAULTS = {
    "cardio": (10, 20, 0),
    "olympicWeightlifting": (3, 6, 180),
    "plyometrics": (6, 12, 90),
    "powerlifting": (3, 6, 180),
    "strength": (8, 12, 90),
    "stretching": (1, 3, 30),
    "strongman": (6, 10, 120),
}

ACRONYM_TOKENS = {
    "ez": "EZ",
    "trx": "TRX",
    "rdl": "RDL",
    "v.": "v.",
    "ii": "II",
    "iii": "III",
}


def fetch(url: str) -> bytes:
    request = urllib.request.Request(
        url,
        headers={"User-Agent": "fitrelay-exercise-importer"},
    )
    last_error: Exception | None = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.read()
        except Exception as error:  # noqa: BLE001 - preserve the last network error
            last_error = error
            time.sleep(0.5 * (attempt + 1))
    assert last_error is not None
    raise last_error


def slugify(value: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", value.lower()).strip("_")


def format_exercise_name(raw: str) -> str:
    def cap_word(match: re.Match[str]) -> str:
        word = match.group(0)
        lower = word.lower()
        if lower in ACRONYM_TOKENS:
            return ACRONYM_TOKENS[lower]
        if lower in {"of", "on", "in", "to", "with", "and", "at", "for", "by"}:
            return lower
        return word[0].upper() + word[1:]

    formatted = re.sub(r"[A-Za-z][A-Za-z0-9.]*", cap_word, raw.strip())
    if formatted:
        formatted = formatted[0].upper() + formatted[1:]
    return formatted


def dart_string(value: str) -> str:
    return json.dumps(value, ensure_ascii=False).replace("$", r"\$")


def load_catalog(source_dir: Path | None) -> list[dict[str, Any]]:
    if source_dir is not None:
        json_path = source_dir / "data" / "exercises.json"
        catalog = json.loads(json_path.read_text(encoding="utf-8"))
    else:
        catalog = json.loads(fetch(DATA_URL))
    if not isinstance(catalog, list):
        raise SystemExit("upstream catalog is not a JSON array")
    return catalog


def build_slug_map(catalog: list[dict[str, Any]]) -> dict[str, str]:
    counts: dict[str, int] = {}
    for entry in catalog:
        if entry["id"] in CURATED_ASSETS:
            continue
        base = f"ex_{slugify(entry['name'])}"
        counts[base] = counts.get(base, 0) + 1

    slugs: dict[str, str] = {}
    for entry in catalog:
        source_id = entry["id"]
        if source_id in CURATED_ASSETS:
            continue
        base = f"ex_{slugify(entry['name'])}"
        slug = base if counts[base] == 1 else f"{base}_{source_id}"
        slugs[source_id] = slug
    return slugs


def validate_catalog(catalog: list[dict[str, Any]]) -> None:
    source_ids = [entry.get("id") for entry in catalog]
    if len(source_ids) != len(set(source_ids)):
        raise SystemExit("upstream catalog contains duplicate source IDs")

    missing_curated = sorted(set(CURATED_ASSETS) - set(source_ids))
    if missing_curated:
        raise SystemExit(
            f"missing curated upstream entries: {', '.join(missing_curated)}"
        )

    errors: list[str] = []
    for entry in catalog:
        source_id = entry.get("id")
        name = entry.get("name")
        image = entry.get("image")
        gif_url = entry.get("gif_url")
        target = entry.get("target")
        body_part = entry.get("body_part")
        equipment = entry.get("equipment")
        steps = entry.get("instruction_steps")

        if not isinstance(source_id, str) or not source_id:
            errors.append("entry without a source ID")
            continue
        if not isinstance(name, str) or not name:
            errors.append(f"{source_id}: missing name")
        if not isinstance(image, str) or not image:
            errors.append(f"{source_id}: missing image path")
        if not isinstance(gif_url, str) or not gif_url:
            errors.append(f"{source_id}: missing gif_url path")
        if target not in TARGET_MUSCLE_LABELS and body_part not in BODY_PART_FALLBACK_LABELS:
            errors.append(
                f"{source_id}: unsupported target/body_part {target!r}/{body_part!r}"
            )
        if equipment not in EQUIPMENT_ENUMS:
            errors.append(f"{source_id}: unsupported equipment {equipment!r}")
        if not isinstance(steps, dict):
            errors.append(f"{source_id}: instruction_steps is not an object")

    if errors:
        raise SystemExit("\n".join(errors[:50]))

    slug_map = build_slug_map(catalog)
    if len(slug_map) != len(set(slug_map.values())):
        raise SystemExit("generated slug collision detected")


def local_asset_stem(entry: dict[str, Any]) -> str:
    source_id = entry["id"]
    if source_id in CURATED_ASSETS:
        return CURATED_ASSETS[source_id]
    short_slug = slugify(entry["name"]).replace("_", "-")[:56].strip("-")
    return f"{source_id}-{short_slug}"


def local_asset_paths(entry: dict[str, Any]) -> tuple[Path, Path]:
    stem = local_asset_stem(entry)
    return (
        OUTPUT / f"{stem}{THUMB_SUFFIX}",
        OUTPUT / f"{stem}{ANIM_SUFFIX}",
    )


def infer_category(entry: dict[str, Any]) -> str:
    name = entry["name"].lower()
    body_part = entry["body_part"].lower()
    target = entry["target"].lower()
    equipment = entry["equipment"].lower()

    if (
        body_part == "cardio"
        or target == "cardiovascular system"
        or equipment in CARDIO_EQUIPMENT
    ):
        return "cardio"
    if (
        "stretch" in name
        or "yoga" in name
        or "pose" in name
        or "mobility" in name
        or (equipment == "roller" and "wheel" not in name)
    ):
        return "stretching"
    if any(
        kw in name
        for kw in (
            "snatch",
            "power clean",
            "hang clean",
            "clean and",
            "clean &",
            "split jerk",
            "push jerk",
            "clean pull",
        )
    ):
        return "olympicWeightlifting"
    if equipment in {"tire", "hammer"} or any(
        kw in name for kw in ("farmer", "sled ", "yoke", "atlas", "tire flip")
    ):
        return "strongman"
    if any(
        kw in name
        for kw in (
            "jump",
            "hop ",
            "hops",
            "bound",
            "clap ",
            "plyo",
            "explosive",
            "slam",
            "throw",
        )
    ):
        return "plyometrics"
    if equipment in {"barbell", "olympic barbell"} and any(
        kw in name
        for kw in (
            "barbell deadlift",
            "barbell sumo deadlift",
            "barbell full squat",
            "barbell rack pull",
            "barbell floor press",
            "barbell good morning",
            "barbell box squat",
        )
    ):
        return "powerlifting"
    return "strength"


def infer_level(entry: dict[str, Any], category: str) -> str:
    name = entry["name"].lower()
    equipment = entry["equipment"].lower()

    if category in {"olympicWeightlifting", "strongman", "plyometrics"} or any(
        kw in name
        for kw in (
            "one arm",
            "single leg",
            "pistol",
            "handstand",
            "muscle up",
            "dragon flag",
            "planche",
            "human flag",
            "archer",
        )
    ):
        return "进阶"
    if category in {"stretching", "cardio"} or equipment in {
        "assisted",
        "leverage machine",
        "smith machine",
        "cable",
        "band",
        "resistance band",
        "stability ball",
        "roller",
    }:
        return "入门"
    if equipment in {
        "barbell",
        "olympic barbell",
        "kettlebell",
        "trap bar",
        "ez barbell",
        "weighted",
    }:
        return "中级"
    return "入门"


def muscle_label(entry: dict[str, Any], category: str) -> str:
    if category == "cardio":
        return "有氧"
    target = entry.get("target", "")
    if target in TARGET_MUSCLE_LABELS:
        return TARGET_MUSCLE_LABELS[target]
    return BODY_PART_FALLBACK_LABELS.get(entry.get("body_part", ""), "全身")


def zh_instructions(entry: dict[str, Any]) -> list[str]:
    steps_map = entry.get("instruction_steps") or {}
    zh_steps = [
        str(step).strip()
        for step in (steps_map.get("zh") or [])
        if str(step).strip()
    ]
    if zh_steps:
        return zh_steps
    en_steps = [
        str(step).strip()
        for step in (steps_map.get("en") or [])
        if str(step).strip()
    ]
    if en_steps:
        return en_steps
    return ["保持动作可控，循序渐进完成每一次动作。"]


def encode_thumb_webp(data: bytes, destination: Path) -> None:
    cwebp = shutil.which("cwebp")
    if cwebp is None:
        raise RuntimeError("cwebp is required to encode exercise thumbnails")
    source = destination.with_suffix(".source.jpg")
    temporary = destination.with_suffix(".tmp.webp")
    source.write_bytes(data)
    try:
        subprocess.run(
            [
                cwebp,
                "-quiet",
                "-mt",
                "-m",
                "6",
                "-q",
                str(THUMB_QUALITY),
                str(source),
                "-o",
                str(temporary),
            ],
            check=True,
        )
        temporary.replace(destination)
    finally:
        source.unlink(missing_ok=True)
        temporary.unlink(missing_ok=True)


def encode_anim_webp(data: bytes, destination: Path) -> None:
    gif2webp = shutil.which("gif2webp")
    if gif2webp is None:
        raise RuntimeError("gif2webp is required to encode exercise animations")
    source = destination.with_suffix(".source.gif")
    temporary = destination.with_suffix(".tmp.webp")
    source.write_bytes(data)
    try:
        subprocess.run(
            [
                gif2webp,
                "-quiet",
                "-lossy",
                "-m",
                "4",
                "-q",
                str(ANIM_QUALITY),
                str(source),
                "-o",
                str(temporary),
            ],
            check=True,
        )
        temporary.replace(destination)
    finally:
        source.unlink(missing_ok=True)
        temporary.unlink(missing_ok=True)


def generated_dart(catalog: list[dict[str, Any]]) -> str:
    slug_map = build_slug_map(catalog)
    entries = [
        entry for entry in catalog if entry["id"] not in CURATED_ASSETS
    ]
    lines = [
        "// GENERATED CODE - DO NOT MODIFY BY HAND.",
        "//",
        f"// Source: {UPSTREAM_REPOSITORY}",
        f"// Revision: {UPSTREAM_REF}",
        f"// Imported entries in this file: {len(entries)}",
        "",
        "part of 'exercise_catalog.dart';",
        "",
        "const generatedExerciseCatalog = <ExerciseCatalogEntry>[",
    ]

    for entry in entries:
        source_id = entry["id"]
        category = infer_category(entry)
        reps_min, reps_max, rest_seconds = CATEGORY_DEFAULTS[category]
        thumb_path, anim_path = local_asset_paths(entry)
        instructions = zh_instructions(entry)
        level = infer_level(entry, category)
        equipment = EQUIPMENT_ENUMS[entry["equipment"]]
        display_name = format_exercise_name(entry["name"])
        target = str(entry.get("target") or "").strip().lower()
        secondary = [
            str(m).strip().lower()
            for m in (entry.get("secondary_muscles") or [])
            if str(m).strip()
        ]

        lines.extend(
            [
                "  ExerciseCatalogEntry(",
                f"    slug: {dart_string(slug_map[source_id])},",
                f"    sourceId: {dart_string(source_id)},",
                f"    name: {dart_string(display_name)},",
                f"    muscle: {dart_string(muscle_label(entry, category))},",
                f"    equipment: ExerciseEquipment.{equipment},",
                f"    category: ExerciseCategory.{category},",
                f"    level: {dart_string(level)},",
                f"    targetMuscle: {dart_string(target)},",
                "    secondaryMuscles: [",
                *[f"      {dart_string(m)}," for m in secondary],
                "    ],",
                "    images: [",
                f"      {dart_string('assets/exercise_library/' + thumb_path.name)},",
                f"      {dart_string('assets/exercise_library/' + anim_path.name)},",
                "    ],",
                "    instructions: [",
                *[f"      {dart_string(step)}," for step in instructions],
                "    ],",
                "    cue: '保持动作可控；若出现疼痛或明显不适，请立即停止。',",
                "    defaultLoadKg: 0,",
                f"    repsMin: {reps_min},",
                f"    repsMax: {reps_max},",
                f"    restSeconds: {rest_seconds},",
                "  ),",
            ]
        )

    lines.extend(["];", ""])
    return "\n".join(lines)


def media_jobs(
    catalog: list[dict[str, Any]],
) -> list[tuple[str, Path, bool]]:
    """Return `(relative_source_path, destination_path, is_anim)` tuples."""
    jobs: list[tuple[str, Path, bool]] = []
    for entry in catalog:
        thumb_dest, anim_dest = local_asset_paths(entry)
        jobs.append((entry["image"], thumb_dest, False))
        jobs.append((entry["gif_url"], anim_dest, True))
    return jobs


def process_media_job(
    job: tuple[str, Path, bool],
    *,
    source_dir: Path | None,
    refresh: bool,
) -> tuple[Path, bool]:
    rel_src, destination, is_anim = job
    if (
        not refresh
        and destination.is_file()
        and destination.stat().st_size >= 512
    ):
        return destination, False

    if source_dir is not None:
        src_path = source_dir / rel_src
        if not src_path.is_file():
            raise RuntimeError(f"missing source media file: {src_path}")
        data = src_path.read_bytes()
    else:
        data = fetch(f"{RAW_ROOT}/{rel_src}")
    if not data:
        raise RuntimeError(f"empty media data for {rel_src}")

    if is_anim:
        encode_anim_webp(data, destination)
    else:
        encode_thumb_webp(data, destination)
    return destination, True


def verify_assets(
    jobs: list[tuple[str, Path, bool]],
) -> list[tuple[Path, str]]:
    problems: list[tuple[Path, str]] = []
    for _, destination, _ in jobs:
        if not destination.is_file():
            problems.append((destination, "missing"))
            continue
        if destination.stat().st_size < 512:
            problems.append((destination, "file is unexpectedly small"))
            continue
        with destination.open("rb") as image:
            header = image.read(12)
        if not (header.startswith(b"RIFF") and header[8:12] == b"WEBP"):
            problems.append((destination, "invalid WebP header"))
    return problems


def remove_orphan_assets(expected_paths: set[Path]) -> int:
    removed = 0
    if not OUTPUT.is_dir():
        return 0
    for existing in OUTPUT.iterdir():
        if existing.is_file() and existing not in expected_paths:
            existing.unlink()
            removed += 1
    return removed


def download_and_extract_archive(temp_dir: Path) -> Path:
    archive_path = temp_dir / "archive.tar.gz"
    archive_path.write_bytes(fetch(ARCHIVE_URL))
    with tarfile.open(archive_path, "r:gz") as tar:
        tar.extractall(temp_dir, filter="data")
    extracted = temp_dir / f"exercises-dataset-{UPSTREAM_REF}"
    if not extracted.is_dir():
        candidates = [p for p in temp_dir.iterdir() if p.is_dir()]
        if not candidates:
            raise RuntimeError("archive did not contain expected directory")
        extracted = candidates[0]
    return extracted


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify generated catalog and all local assets without rewriting",
    )
    parser.add_argument(
        "--refresh",
        action="store_true",
        help="re-encode media that already exists",
    )
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=None,
        help="local extracted exercises-dataset directory (avoids network fetches)",
    )
    parser.add_argument(
        "--jobs",
        type=int,
        default=8,
        help="parallel media conversion workers (default: 8)",
    )
    args = parser.parse_args()

    source_dir: Path | None = args.source_dir
    temp_ctx: tempfile.TemporaryDirectory[str] | None = None
    try:
        if not args.check and source_dir is None:
            temp_ctx = tempfile.TemporaryDirectory()
            source_dir = download_and_extract_archive(Path(temp_ctx.name))

        catalog = load_catalog(source_dir)
        validate_catalog(catalog)
        expected_dart = generated_dart(catalog)
        jobs = media_jobs(catalog)
        expected_paths = {dest for _, dest, _ in jobs}

        if args.check:
            problems: list[str] = []
            if not GENERATED_DART.is_file():
                problems.append(
                    f"missing generated catalog: {GENERATED_DART.relative_to(ROOT)}"
                )
            elif GENERATED_DART.read_text(encoding="utf-8") != expected_dart:
                problems.append(
                    f"stale generated catalog: {GENERATED_DART.relative_to(ROOT)}"
                )
            asset_problems = verify_assets(jobs)
            if asset_problems:
                paths = "\n".join(
                    f"{path.relative_to(ROOT)}: {reason}"
                    for path, reason in asset_problems[:30]
                )
                problems.append(f"invalid local assets:\n{paths}")
            if problems:
                raise SystemExit("\n".join(problems))
        else:
            OUTPUT.mkdir(parents=True, exist_ok=True)
            GENERATED_DART.parent.mkdir(parents=True, exist_ok=True)
            GENERATED_DART.write_text(expected_dart, encoding="utf-8")

            converted = 0
            with concurrent.futures.ThreadPoolExecutor(
                max_workers=max(1, args.jobs)
            ) as executor:
                futures = [
                    executor.submit(
                        process_media_job,
                        job,
                        source_dir=source_dir,
                        refresh=args.refresh,
                    )
                    for job in jobs
                ]
                for future in concurrent.futures.as_completed(futures):
                    _, changed = future.result()
                    converted += int(changed)

            removed = remove_orphan_assets(expected_paths)
            asset_problems = verify_assets(jobs)
            if asset_problems:
                paths = "\n".join(
                    f"{path.relative_to(ROOT)}: {reason}"
                    for path, reason in asset_problems[:30]
                )
                raise SystemExit(
                    f"invalid local assets after import:\n{paths}"
                )

            print(
                f"encoded {converted} media files (removed {removed} stale); "
                f"verified {len(catalog)} exercises and {len(jobs)} WebP assets"
            )

        digest = hashlib.sha256(expected_dart.encode()).hexdigest()[:12]
        print(
            f"catalog OK: {len(catalog)} exercises, {len(jobs)} assets, "
            f"generated sha256 {digest}"
        )
    finally:
        if temp_ctx is not None:
            temp_ctx.cleanup()


if __name__ == "__main__":
    main()
