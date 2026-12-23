"""
forget_time.py - make the BG3 AI characters forget a stretch of play.

Use it after you reload a save to undo something, such as a fight you started
by accident. Everything recorded between two times is removed:

  * chat lines in every character's chat log
  * relationship notes and log lines, and the score change each note made
  * the memory keeper's archived lines

Then the memory keeper rewrites the biographies without them.

    python forget_time.py --from "2026-12-17 15:26" --to "2026-12-17 15:30"
        shows what would be forgotten; changes nothing
    python forget_time.py --from "2026-12-17 15:26" --to "2026-12-17 15:30" --apply
        forgets it (the BG3 AI app and the memory keeper must be closed)
    add --wait to wait until the app and the memory keeper have closed

Times are your PC's clock. Every file that changes is copied first to
rollbacks\\<date-time>\\ next to this file.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import memory_keeper as mk  # noqa: E402

TIME_FORMATS = ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M")


def to_utc(text: str) -> str:
    """Your clock -> the app's chat-log clock (UTC), as 'YYYY-MM-DD HH:MM:SS'."""
    for fmt in TIME_FORMATS:
        try:
            local = datetime.strptime(text.strip(), fmt)
            return local.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
        except ValueError:
            continue
    raise SystemExit(f'"{text}" is not a time like "2026-12-17 15:26".')


class Window:
    def __init__(self, start_utc: str, end_utc: str):
        self.start, self.end = start_utc, end_utc

    def __contains__(self, stamp) -> bool:
        text = str(stamp or "").replace("T", " ")[:19]
        return len(text) == 19 and self.start <= text <= self.end


# --------------------------------------------------------------------------- #
# what is running
# --------------------------------------------------------------------------- #

def app_names(root: Path, tav: str) -> list[str]:
    try:
        options = mk.read_json(mk.keeper_root(root, tav) / "options.json", attempts=1)
    except (OSError, ValueError):
        options = None
    names = options.get("app_process_names") if isinstance(options, dict) else None
    return [str(n) for n in names or [] if str(n).strip()] or ["BG3-AI-App.exe"]


def keepers_running(root: Path) -> int:
    """memory_keeper.py processes working on this data folder. -1 if it cannot tell."""
    command = ("Get-CimInstance Win32_Process -Filter \"Name like 'python%' or Name like 'py.exe'\" | "
               "ForEach-Object { $_.CommandLine }")
    try:
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        out = subprocess.run(["powershell", "-NoProfile", "-Command", command], capture_output=True,
                             text=True, timeout=60, creationflags=flags).stdout
    except (OSError, subprocess.SubprocessError):
        return -1
    default = str(mk.default_root()).lower()
    count = 0
    for line in out.splitlines():
        low = line.lower()
        if "memory_keeper.py" not in low:
            continue
        their_root = default
        if "--root" in low:
            their_root = low.split("--root", 1)[1].strip().strip('"').split('"')[0].strip()
        if os.path.normcase(their_root.rstrip("\\/")) == os.path.normcase(str(root).lower().rstrip("\\/")):
            count += 1
    return count


def busy(root: Path, tav: str) -> str:
    if mk.app_running({"app_process_names": app_names(root, tav)}):
        return "the BG3 AI app is open"
    keepers = keepers_running(root)
    if keepers < 0:
        return "cannot check whether the memory keeper is running"
    if keepers:
        return "the memory keeper is still running"
    return ""


def wait_until_closed(root: Path, tav: str, hours: float) -> bool:
    deadline = time.time() + hours * 3600
    said = ""
    clear = 0
    while time.time() < deadline:
        reason = busy(root, tav)
        if reason:
            clear = 0
            if reason != said:
                print(f"{mk.now_stamp()}  waiting: {reason}", flush=True)
                said = reason
        else:
            clear += 1
            if clear >= 2:  # closed on two checks in a row
                return True
        time.sleep(10)
    return False


# --------------------------------------------------------------------------- #
# forgetting
# --------------------------------------------------------------------------- #

def card_files(root: Path, tav: str) -> list[Path]:
    folder = mk.tav_root(root, tav)
    files = sorted((folder / "characters").glob("*.json"))
    if (folder / "tav_card.json").exists():
        files.append(folder / "tav_card.json")
    return files


def forget_in_card(card: dict, window: Window) -> list[str]:
    """Remove what the window holds from one card. Returns plain-English notes."""
    notes = []
    log = card.get("chat_action_log")
    if isinstance(log, list):
        kept = [e for e in log if not (isinstance(e, dict) and e.get("recorded_at_real") in window)]
        if len(kept) != len(log):
            notes.append(f"{len(log) - len(kept)} chat lines")
            card["chat_action_log"] = kept
    history = card.get("relationship_history")
    if isinstance(history, list):
        kept = [h for h in history
                if not (isinstance(h, dict) and (h.get("timestamp") or h.get("recorded_at_real")) in window)]
        if len(kept) != len(history):
            notes.append(f"{len(history) - len(kept)} relationship history notes")
            card["relationship_history"] = kept
    relationships = card.get("relationships")
    if isinstance(relationships, dict):
        dropped_lines = 0
        for target, rel in relationships.items():
            if not isinstance(rel, dict) or not isinstance(rel.get("log"), list):
                continue
            drop = [e for e in rel["log"] if isinstance(e, dict) and e.get("recorded_at_real") in window]
            if not drop:
                continue
            rel["log"] = [e for e in rel["log"]
                          if not (isinstance(e, dict) and e.get("recorded_at_real") in window)]
            dropped_lines += len(drop)
            delta = 0.0
            for entry in drop:
                try:
                    delta += float(entry.get("delta") or 0)
                except (TypeError, ValueError):
                    pass
            value = rel.get("value")
            if delta and isinstance(value, (int, float)) and not isinstance(value, bool):
                new_value = value - delta
                if isinstance(value, int) and float(new_value).is_integer():
                    new_value = int(new_value)
                rel["value"] = new_value
                notes.append(f"score toward {target} {value:+g} -> {new_value:+g}")
        if dropped_lines:
            notes.append(f"{dropped_lines} relationship log lines")
    return notes


def forget_in_archive(store: dict, window: Window) -> dict:
    removed = {}
    for name, bucket in (store.get("characters") or {}).items():
        entries = bucket.get("entries") if isinstance(bucket, dict) else None
        if not isinstance(entries, dict):
            continue
        gone = [key for key, value in entries.items()
                if isinstance(value, list) and value and value[0] in window]
        for key in gone:
            del entries[key]
        if gone:
            removed[name] = len(gone)
    return removed


def card_text(card: dict) -> str:
    # The app's own format: sorted keys, no spaces (checked to round-trip byte-for-byte).
    return json.dumps(card, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def store_text(store: dict) -> str:
    return json.dumps(store, ensure_ascii=False, separators=(",", ":"))  # memory_keeper.write_json format


def main(argv: list[str]) -> int:
    try:
        sys.stdout.reconfigure(errors="replace")
    except AttributeError:
        pass
    parser = argparse.ArgumentParser(description="Make the BG3 AI characters forget a stretch of play.")
    parser.add_argument("--from", dest="start", required=True, help='Start, your clock: "2026-12-17 15:26"')
    parser.add_argument("--to", dest="end", required=True, help='End, your clock: "2026-12-17 15:30"')
    parser.add_argument("--apply", action="store_true", help="Change the files. Without it, only shows what would go.")
    parser.add_argument("--wait", action="store_true", help="With --apply: wait for the app and the memory keeper to close.")
    parser.add_argument("--wait-hours", type=float, default=12.0, help=argparse.SUPPRESS)
    parser.add_argument("--no-rebuild", action="store_true", help="Do not run the memory keeper afterwards.")
    parser.add_argument("--root", default=str(mk.default_root()), help="BG3-AI-App userdata folder.")
    args = parser.parse_args(argv)

    root = Path(args.root)
    tav = mk.active_tav(root)
    window = Window(to_utc(args.start), to_utc(args.end))
    if window.start > window.end:
        raise SystemExit("--from is later than --to.")
    print(f"Tav {tav}: forgetting {args.start} to {args.end} your time "
          f"({window.start} to {window.end} in the app's UTC chat times).")

    if args.apply:
        reason = busy(root, tav)
        if reason and args.wait:
            if not wait_until_closed(root, tav, args.wait_hours):
                print("Gave up waiting. Nothing was changed.")
                return 3
        elif reason:
            print(f"Nothing was changed: {reason}. Close it first, or add --wait.")
            return 1

    # Read everything, work out the changes in memory.
    changes = []  # (path, original text, new text, notes)
    for path in card_files(root, tav):
        raw = path.read_bytes()
        original = raw.decode("utf-8-sig")
        card = json.loads(original)
        notes = forget_in_card(card, window)
        if notes:
            new = card_text(card)
            if raw.startswith(b"\xef\xbb\xbf"):
                new = "﻿" + new
            changes.append((path, raw, new, notes, str(card.get("id") or path.stem)))
    store_path = mk.keeper_root(root, tav) / "memory.json"
    archive = {}
    store_change = None
    if store_path.exists():
        raw = store_path.read_bytes()
        store = json.loads(raw.decode("utf-8-sig"))
        archive = forget_in_archive(store, window)
        if archive:
            store["changed_at"] = mk.now_stamp()
            store_change = (store_path, raw, store_text(store))

    if not changes and not archive:
        print("Nothing recorded in that time. Nothing to do.")
        return 0
    for _, _, _, notes, name in changes:
        print(f"  {name}: " + ", ".join(notes))
    for name, count in archive.items():
        print(f"  memory keeper archive, {name}: {count} lines")
    if not args.apply:
        print("\nShown only. Add --apply to forget it.")
        return 0

    # Last check right before writing: the app may have been reopened.
    reason = busy(root, tav)
    if reason:
        print(f"Nothing was changed: {reason}.")
        return 1
    for path, raw, *_ in changes + ([store_change] if store_change else []):
        if path.read_bytes() != raw:
            print(f"Nothing was changed: {path.name} changed while this ran. Run it again.")
            return 1

    backup = HERE / "rollbacks" / datetime.now().strftime("%Y%m%d-%H%M%S")
    (backup / "characters").mkdir(parents=True, exist_ok=True)
    for path, *_ in changes:
        shutil.copy2(path, backup / ("characters" if path.parent.name == "characters" else "") / path.name)
    if store_change:
        shutil.copy2(store_path, backup / "memory.json")
    (backup / "README.txt").write_text(
        f"Copies from before forget_time.py removed {args.start} to {args.end} (your time).\r\n"
        f"To undo: close the app, copy characters\\*.json back into {mk.tav_root(root, tav) / 'characters'},\r\n"
        f"tav_card.json into {mk.tav_root(root, tav)} and memory.json into {mk.keeper_root(root, tav)}.\r\n",
        encoding="utf-8")

    for path, raw, new, *_ in changes:
        path.write_bytes(new.encode("utf-8"))
    if store_change:
        store_change[0].write_bytes(store_change[2].encode("utf-8"))
    mk.Log(mk.keeper_root(root, tav) / "keeper.log")(
        f"forget_time: removed {args.start} to {args.end} from {len(changes)} cards and "
        f"{sum(archive.values())} archived lines. Copies: {backup}")
    print(f"\nDone. Copies of every changed file: {backup}", flush=True)

    if args.no_rebuild:
        return 0
    print("Rewriting the biographies with the memory keeper...", flush=True)
    result = subprocess.run([sys.executable, str(HERE / "memory_keeper.py"), "--once", "--root", str(root)])
    if result.returncode != 0:
        print("The memory keeper did not finish; it rewrites the biographies next time it runs.")
        return 4
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
