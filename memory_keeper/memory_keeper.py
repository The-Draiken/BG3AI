"""
BG3 AI memory keeper. Long-term character memory without an AI.

The BG3 AI app already sends each character's last 100 chat lines with every
prompt. What a character forgets is everything older than that. This program
keeps those older lines in its own archive, ranks them, and writes the best of
them back into each card's dynamic biography, together with a short timeline
(fights, level-ups, Raise Dead...) and the facts you pin.

The app only reads character cards when it starts, and it saves its own copy
of a card every time a chat line arrives. So this program never edits a card
while the app is open. While the app runs it only reads. It writes memory when
the app is closed: right before the launcher opens the app, and right after
you close it.

It finds the app's data on its own (%AppData%\\Godot\\app_userdata\\BG3-AI-App),
so this file can live in any folder. Use --root to point it somewhere else.

Usage
  python memory_keeper.py --launch     write memory, open the app, keep reading
                                        until it closes, then write memory again
  python memory_keeper.py              keep running in the background
  python memory_keeper.py --once       write memory now (the app must be closed)
  python memory_keeper.py --preview Astarion
                                        print what Astarion would remember
  python memory_keeper.py --status     short summary per character

Your files live in tavs\\<Your Tav>\\memory_keeper\\
  pins.json      facts a character must never forget (you edit this)
  options.json   settings (you can edit this)
  memory.json    the archive this program keeps (do not edit)
  keeper.log     what it did
  backups\\       copies of cards from before each change
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

VERSION = "1.1"


def default_root() -> Path:
    """Next to settings.json if this file sits in the app folder, else the usual AppData place."""
    here = Path(__file__).resolve().parent
    if (here / "settings.json").exists():
        return here
    appdata = os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming")
    return Path(appdata) / "Godot" / "app_userdata" / "BG3-AI-App"


MARK_PINS = "### Never forget"
MARK_TIMELINE = "### Story so far"
MARK_MOMENTS = "### Remembered moments"
MARK_EARLIER = "### Earlier notes"
OLD_MARK_STORY = "### Story"  # written by memory_consolidator.py
OLD_LEDGER = "memory_ledger.json"  # memory_consolidator.py settings, migrated once
OLD_LOG = "memory_consolidator.log"

COMPANIONS = [
    "Lae'zel", "Shadowheart", "Gale", "Astarion", "Wyll",
    "Karlach", "Halsin", "Jaheira", "Minsc", "Minthara",
]

DEFAULT_IGNORE = [
    r"health changed", r"entered combat", r"left combat", r"gained \d+ gold",
    r"cast Target_", r"cast Shout_", r"used Wooden", r"used Travel-", r"used Vase",
    r"used Crate", r"used Chest", r"used Barrel", r"used Trunk",
    r"attempted to follow", r"attempted to move",
]

# Words that usually mark something worth remembering: promises, plans,
# danger, the tadpole plot, people and places. Lines with them rank higher.
DEFAULT_IMPORTANT = [
    "promise", "swear", "vow", "oath", "plan", "deal", "agree", "remember",
    "never", "forget", "owe", "trust", "betray", "secret", "truth", "lie",
    "love", "kiss", "hate", "kill", "killed", "dead", "die", "died", "death",
    "tadpole", "parasite", "illithid", "mind flayer", "flayer", "ceremorph",
    "cure", "healer", "absolute", "cult", "gith", "githyanki", "creche",
    "artefact", "artifact", "prism", "guardian", "dream", "nautiloid",
    "goblin", "druid", "grove", "camp", "ruins", "underdark", "moonrise",
    "baldur", "zhentarim", "harper", "cambion", "devil", "deal", "contract",
    "rescue", "save", "steal", "stole", "map", "key", "warning", "danger",
    "leader", "leave", "stay", "together", "family", "god", "goddess",
]

NAME_STOPWORDS = {
    "i", "i'm", "i'll", "i've", "i'd", "you", "we", "they", "he", "she", "it",
    "the", "a", "an", "and", "but", "or", "so", "if", "then", "when", "what",
    "why", "how", "who", "where", "that", "this", "these", "those", "there",
    "okay", "ok", "oh", "ah", "fine", "good", "well", "yes", "no", "gods",
    "my", "your", "our", "their", "his", "her", "its", "let", "let's", "don't",
    "can't", "won't", "it's", "that's", "there's", "here", "now", "still",
}

VERBS = {
    "said": "said", "says": "said", "say": "said",
    "think": "thought", "thinks": "thought", "thought": "thought",
    "whispers": "whispered", "whispered": "whispered", "whisper": "whispered",
    "shouts": "shouted", "shouted": "shouted",
    "asks": "asked", "asked": "asked",
}

SPEECH_ATOM = re.compile(
    r'^(?P<who>[^"]{1,80}?) (?P<verb>said|says|say|thinks|think|thought|whispers|whispered|whisper|shouts|shouted|asks|asked)\b[,:]?\s*(?P<body>".*)$',
    re.S,
)
SPEECH_SPLIT = re.compile(r'(?<=")\s*;\s*then\s+')
EVENT_SPLIT = re.compile(r";\s*then\s+")
STAGE_DIRECTION = re.compile(r"\*[^*]{0,400}\*")

LEVEL_UP = re.compile(r"^(?P<who>.+?) grew more capable", re.I)
RAISED = re.compile(r"^(?P<who>.+?) (?:used|cast) (?:Raise Dead|Target_RaiseDead|Revivify|Target_Revivify|Scroll of Revivify)", re.I)
DIED = re.compile(r"^(?P<who>.+?) (?:died|was killed|was slain|has died)\b", re.I)
DOWNED = re.compile(r"^(?P<who>.+?) (?:was downed|fell unconscious|was knocked (?:out|unconscious))\b", re.I)
JOINED = re.compile(r"^(?P<who>.+?) joined (?:the|your) party", re.I)
LEFT_PARTY = re.compile(r"^(?P<who>.+?) left (?:the|your) party", re.I)
LONG_REST = re.compile(r"\b(?:took|finished|had) a long rest\b", re.I)
COMBAT = re.compile(r"(entered combat|left combat|battle continued|health changed| cast [A-Za-z]+_)", re.I)
IN_BATTLE = re.compile(r"(entered combat|battle continued)", re.I)  # only real fights report these
# Who took part: someone attacking or joining combat. A health change alone does
# not count (a revived friend's health changes too).
COMBATANT = re.compile(r"^(?P<who>.+?)(?: cast (?:Target|Projectile|Zone|Wall|Rush|Throw)_| entered combat)")

# Combat bookkeeping and app internals: true but not worth remembering.
DEFAULT_MINOR = ["hp", "heartbeat", "dash", "initiative", "bonus action", "spell slot"]

BATTLE_GAP_SECONDS = 600.0

# Extra text the game puts after some names, on its own line. NPCs changed by
# the Realms Restored mods come through as "Alfira\nREALMS RESTORED - [2] Heads".
# It is cut out so their lines count as Alfira's, not skipped or garbled.
DEFAULT_NAME_TAGS = [r"[ \t]*\r?\n[ \t]*REALMS RESTORED - \[\d+\] (?:NPC Names|[A-Za-z]+)"]


# --------------------------------------------------------------------------- #
# small helpers
# --------------------------------------------------------------------------- #

def now_stamp() -> str:
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def flat(text: str) -> str:
    return " ".join(str(text or "").split())


def norm(text: str) -> str:
    return flat(text).lower()


def short_hash(text: str) -> str:
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:16]


def read_json(path: Path, default=None, attempts: int = 3):
    """Read JSON, retrying briefly: the app may be halfway through a save."""
    last_error = None
    for attempt in range(attempts):
        try:
            return json.loads(path.read_text(encoding="utf-8-sig"))
        except FileNotFoundError:
            return default
        except (OSError, ValueError) as exc:
            last_error = exc
            time.sleep(0.4 * (attempt + 1))
    raise last_error


def write_json(path: Path, data, pretty: bool = False) -> None:
    """Write through a temp file and swap it in, retrying if Windows has it locked."""
    path.parent.mkdir(parents=True, exist_ok=True)
    if pretty:
        payload = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    else:
        payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    temporary = path.with_name(path.name + ".keeper.tmp")
    for attempt in range(6):
        try:
            temporary.write_text(payload, encoding="utf-8")
            os.replace(temporary, path)
            return
        except PermissionError:
            time.sleep(0.5 * (attempt + 1))
    temporary.write_text(payload, encoding="utf-8")
    os.replace(temporary, path)


def compile_patterns(patterns) -> list:
    out = []
    for pattern in patterns or []:
        try:
            out.append(re.compile(str(pattern), re.I))
        except re.error:
            continue
    return out


def truncate(text: str, limit: int) -> str:
    text = text.strip()
    if limit <= 0 or len(text) <= limit:
        return text
    cut = text[:limit]
    best = max(cut.rfind(". "), cut.rfind("! "), cut.rfind("? "))
    if best >= limit * 0.5:
        return cut[: best + 1].strip()
    space = cut.rfind(" ")
    if space > limit * 0.5:
        cut = cut[:space]
    return cut.rstrip(" ,;:-") + "..."


def parse_time(stamp: str) -> float:
    try:
        return datetime.strptime(stamp, "%Y-%m-%d %H:%M:%S").timestamp()
    except (TypeError, ValueError):
        return 0.0


class Log:
    def __init__(self, path: Path | None):
        self.path = path
        self.last = ("", 0.0)

    def __call__(self, message: str) -> None:
        if message == self.last[0] and time.time() - self.last[1] < 600:
            return  # do not repeat the same warning every pass
        self.last = (message, time.time())
        line = f"{now_stamp()}  {message}"
        try:
            print(line, flush=True)
        except UnicodeEncodeError:
            print(line.encode("ascii", "replace").decode("ascii"), flush=True)
        if self.path is None:
            return
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            if self.path.exists() and self.path.stat().st_size > 1_000_000:
                os.replace(self.path, self.path.with_name(self.path.name + ".1"))
            with self.path.open("a", encoding="utf-8") as handle:
                handle.write(line + "\n")
        except OSError:
            pass


# --------------------------------------------------------------------------- #
# app folders, options, pins, migration from memory_consolidator.py
# --------------------------------------------------------------------------- #

def active_tav(app_root: Path) -> str:
    settings = read_json(app_root / "settings.json")
    if settings is None:
        raise FileNotFoundError(
            f"The BG3 AI app's settings.json was not found in {app_root}. Open the app once, "
            f"or give its data folder with --root."
        )
    name = settings.get("active_tav") if isinstance(settings, dict) else None
    if not isinstance(name, str) or not name.strip():
        raise RuntimeError("settings.json has no active_tav. Open the BG3 AI app once and pick a Tav.")
    return name.strip()


def tav_root(app_root: Path, tav: str) -> Path:
    return app_root / "tavs" / tav


def keeper_root(app_root: Path, tav: str) -> Path:
    return tav_root(app_root, tav) / "memory_keeper"


def card_path(app_root: Path, tav: str, name: str) -> Path | None:
    root = tav_root(app_root, tav)
    if name == tav:
        candidate = root / "tav_card.json"
        return candidate if candidate.exists() else None
    candidate = root / "characters" / f"{name}.json"
    return candidate if candidate.exists() else None


def default_options(tav: str) -> dict:
    watch = list(COMPANIONS)
    if tav not in watch:
        watch.append(tav)
    return {
        "about": (
            "Settings for memory_keeper.py. watch: whose memory is kept. "
            "moments_chars / timeline_chars: how much text each character keeps. "
            "forget_patterns: phrases that must never be remembered. "
            "app_path: the BG3 AI app's .exe, filled in automatically the first time "
            "the app is open while this program runs."
        ),
        "watch": watch,
        "interval_seconds": 20,
        "moments_chars": 4000,
        "timeline_chars": 1000,
        "max_line_chars": 260,
        "include_npc_lines": True,
        "npc_max_distance": 8,
        "disable_ai_consolidation": True,
        "app_path": "",
        "app_process_names": ["BG3-AI-App.exe", "BG3-AI-App.console.exe"],
        "backups_to_keep": 10,
        "ignore_patterns": list(DEFAULT_IGNORE),
        "forget_patterns": [],
        "important_words": list(DEFAULT_IMPORTANT),
        "minor_words": list(DEFAULT_MINOR),
        "name_tags": list(DEFAULT_NAME_TAGS),
        "guidance": {},
        "fixes": {},
        "log_rewrites": {},
    }


def migrate_from_ledger(app_root: Path, tav: str, options: dict, pins: dict, log: Log) -> None:
    """Carry settings and pins over from memory_consolidator.py, once."""
    ledger = read_json(tav_root(app_root, tav) / OLD_LEDGER)
    if not isinstance(ledger, dict):
        return
    for name in ledger.get("watch") or []:
        if isinstance(name, str) and name not in options["watch"]:
            options["watch"].append(name)
    for pattern in ledger.get("ignore_patterns") or []:
        if pattern not in options["ignore_patterns"]:
            options["ignore_patterns"].append(pattern)
    for pattern in ledger.get("forget_patterns") or []:
        if pattern not in options["forget_patterns"]:
            options["forget_patterns"].append(pattern)
    if isinstance(ledger.get("interval_seconds"), (int, float)):
        options["interval_seconds"] = ledger["interval_seconds"]
    if "disable_ai_consolidation" in ledger:
        options["disable_ai_consolidation"] = bool(ledger["disable_ai_consolidation"])
    for source, target in (("guidance", "guidance"), ("prose_fixes", "fixes"), ("log_rewrites", "log_rewrites")):
        value = ledger.get(source)
        if isinstance(value, dict) and value:
            options[target] = value
    for name, lines in (ledger.get("pins") or {}).items():
        if isinstance(lines, list):
            pins.setdefault(name, [])
            for line in lines:
                if isinstance(line, str) and line.strip() and line not in pins[name]:
                    pins[name].append(line)
    log(f"carried over pins and settings from {OLD_LEDGER} (memory_consolidator.py)")


class InputError(Exception):
    """pins.json or options.json could not be read (usually a typo)."""


def read_user_json(path: Path):
    try:
        value = read_json(path, attempts=2)
    except ValueError as exc:
        raise InputError(f"{path.name} has a mistake in it ({exc}). Fix it in a text editor; "
                         f"a missing comma or quote is the usual cause.") from exc
    if value is not None and not isinstance(value, dict):
        raise InputError(f"{path.name} must hold {{ ... }} at the top level.")
    return value


def load_options_and_pins(app_root: Path, tav: str, log: Log) -> tuple[dict, dict]:
    root = keeper_root(app_root, tav)
    options_path = root / "options.json"
    pins_path = root / "pins.json"
    options = read_user_json(options_path)
    pins = read_user_json(pins_path)
    first_run = options is None
    if options is None:
        options = default_options(tav)
    else:
        for key, value in default_options(tav).items():
            options.setdefault(key, value)
    if pins is None:
        pins = {}
    if first_run:
        migrate_from_ledger(app_root, tav, options, pins, log)
        write_json(options_path, options, pretty=True)
    if not pins_path.exists():
        example = {"_example": ["Lae'zel: put facts in a list under the character's exact card name, like the entries below."]}
        write_json(pins_path, {**example, **pins} if not pins else pins, pretty=True)
    if tav not in options["watch"]:
        options["watch"].append(tav)
    pins = {k: v for k, v in pins.items() if not k.startswith("_") and isinstance(v, list)}
    return options, pins


# --------------------------------------------------------------------------- #
# reading the app's cards into the archive (never writes a card)
# --------------------------------------------------------------------------- #

def location_name(card: dict) -> str:
    location = card.get("current_location")
    if isinstance(location, dict):
        for key in ("local_name", "name"):
            value = flat(location.get(key) or "")
            if value:
                return value
    return flat(card.get("location_discovered") or "")


def absorb_card(card: dict, bucket: dict) -> int:
    """Add a card's chat log to the archive. Returns how many entries were new."""
    if isinstance(card.get("card"), dict):  # app backup files wrap the card
        card = card["card"]
    entries = bucket.setdefault("entries", {})
    location = location_name(card)
    added = 0
    for item in card.get("chat_action_log") or []:
        if not isinstance(item, dict):
            continue
        text = str(item.get("text") or "")
        if not text.strip():
            continue
        stamp = str(item.get("recorded_at_real") or "")
        key = short_hash(stamp + "|" + flat(text))
        if key in entries:
            continue
        try:
            game_time = float(item.get("game_time_seconds") or 0)
        except (TypeError, ValueError):
            game_time = 0.0
        distance = item.get("distance_meters")
        try:
            distance = None if distance is None else round(float(distance), 2)
        except (TypeError, ValueError):
            distance = None
        entries[key] = [stamp, game_time, distance, location, text]
        added += 1
    return added


def import_backups(app_root: Path, tav: str, names: list[str], store: dict, log: Log) -> int:
    """First run only: recover older chat lines from the app's card backups."""
    root = tav_root(app_root, tav)
    total = 0
    for name in names:
        files = []
        backup_dir = root / "backups" / name
        if backup_dir.is_dir():
            files += sorted(backup_dir.glob("*.json"))
        old = root / "memory_backup_before_consolidator" / ("tav_card.json" if name == tav else f"{name}.json")
        if old.exists():
            files.append(old)
        bucket = store["characters"].setdefault(name, {})
        for path in files:
            try:
                card = read_json(path, attempts=1)
            except (OSError, ValueError):
                continue
            if isinstance(card, dict):
                total += absorb_card(card, bucket)
    store["backups_imported"] = True
    log(f"recovered {total} older chat lines from the app's backups")
    return max(total, 1)  # non-zero so the archive gets saved even if nothing was found


def harvest(app_root: Path, tav: str, options: dict, store: dict, log: Log) -> int:
    names = [n for n in options["watch"] if card_path(app_root, tav, n) is not None]
    added = 0
    if not store.get("backups_imported"):
        added += import_backups(app_root, tav, names, store, log)
    for name in names:
        path = card_path(app_root, tav, name)
        try:
            card = read_json(path)
        except (OSError, ValueError):
            continue  # the app is mid-save; next pass gets it
        if isinstance(card, dict):
            added += absorb_card(card, store["characters"].setdefault(name, {}))
    if added:
        store["changed_at"] = now_stamp()
    return added


def trim_store(store: dict, limit: int = 8000) -> None:
    for bucket in store.get("characters", {}).values():
        entries = bucket.get("entries", {})
        if len(entries) <= limit:
            continue
        ordered = sorted(entries.items(), key=lambda kv: (parse_time(kv[1][0]), kv[1][1]))
        noise = [k for k, v in ordered if parse_entry(v[4])[0] == "event"]
        drop = noise[: len(entries) - limit]
        if len(drop) < len(entries) - limit:
            keep = set(drop)
            drop += [k for k, _ in ordered if k not in keep][: len(entries) - limit - len(drop)]
        for key in drop:
            entries.pop(key, None)


# --------------------------------------------------------------------------- #
# deciding what a character remembers
# --------------------------------------------------------------------------- #

def parse_entry(text: str):
    """('speech', [(who, verb, body)]) | ('event', [atoms])."""
    text = flat(text)
    parts = []
    for atom in SPEECH_SPLIT.split(text):
        match = SPEECH_ATOM.match(atom.strip())
        if match:
            parts.append((match.group("who").strip(), match.group("verb").lower(), match.group("body")))
    if parts:
        return "speech", parts
    return "event", [a.strip() for a in EVENT_SPLIT.split(text) if a.strip()]


def clean_body(body: str) -> str:
    body = body.strip()
    if body.startswith('"'):
        body = body[1:]
    if body.endswith('"'):
        body = body[:-1]
    body = STAGE_DIRECTION.sub(" ", body)
    body = body.replace('"', "'")
    body = flat(body)
    body = re.sub(r"([—–])\s*[—–]", r"\1", body)  # '— —' left by a removed *action*
    return body.strip(" -—–,;")


def score_line(role: str, bodies: str, important: list[str], party_lower: set[str], minor: list[str] = ()) -> float:
    base = {"self": 30, "tav": 30, "party": 22, "npc": 12}[role]
    lowered = bodies.lower()
    hits = 0
    for word in important:
        if re.search(r"\b" + re.escape(word.lower()) + r"\b", lowered):
            hits += 1
            if hits >= 4:
                break
    chatter = sum(1 for word in minor if re.search(r"\b" + re.escape(word.lower()) + r"\b", lowered))
    names = set()
    for sentence in re.split(r"(?<=[.!?])\s+", bodies):
        words = re.findall(r"[A-Za-z][A-Za-z'\-]+", sentence)
        for word in words[1:]:
            lowered_word = word.lower()
            if word[0].isupper() and lowered_word not in NAME_STOPWORDS and lowered_word not in party_lower:
                names.add(lowered_word)
    numbers = len(re.findall(r"\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten)[- ](?:day|days|night|nights|hour|hours|week|weeks)\b", lowered))
    score = base + hits * 6 + min(len(names), 5) * 3 + min(numbers, 2) * 3 + min(len(bodies) / 40.0, 8)
    if bodies.rstrip().endswith("?") and len(bodies) < 90:
        score -= 5
    score -= min(chatter, 3) * 6
    return score


def format_parts(parts, card_owner: str, limit: int) -> str:
    pieces = []
    per_part = max(80, limit // max(1, len(parts)))
    for index, (who, verb, body) in enumerate(parts):
        speaker = "You" if who.lower() == "you" else who
        if index > 0 and speaker == "You":
            speaker = "you"
        pieces.append(f'{speaker} {VERBS.get(verb, verb)}: "{truncate(body, per_part)}"')
    return " Then ".join(pieces)


def word_set(text: str) -> set:
    return set(re.findall(r"[a-z']+", text.lower()))


def name_set(text: str) -> set:
    """Capitalised words, so 'Mol swore...' and 'Minthara swore...' stay two memories."""
    return {w.lower() for w in re.findall(r"\b[A-Z][A-Za-z'\-]+", text) if w.lower() not in NAME_STOPWORDS}


def build_moments(name: str, tav: str, card: dict, entries: list, options: dict, compiled: dict) -> tuple[list[str], int]:
    """Older lines worth remembering that are no longer in the card's chat log."""
    in_log = {norm(strip_tags(i.get("text") or "", compiled["tags"])) for i in card.get("chat_action_log") or [] if isinstance(i, dict)}
    party_lower = {n.lower() for n in options["watch"]} | {tav.lower()}
    limit = int(options.get("max_line_chars") or 260)
    npc_distance = float(options.get("npc_max_distance") or 8)
    candidates = []
    recent_words: dict[str, list] = {}
    for stamp, game_time, distance, location, text in entries:
        if norm(text) in in_log:
            continue  # the app already sends this line with every prompt
        if any(p.search(text) for p in compiled["forget"]) or any(p.search(text) for p in compiled["ignore"]):
            continue
        kind, parts = parse_entry(text)
        if kind != "speech":
            continue
        cleaned = [(who, verb, clean_body(body)) for who, verb, body in parts]
        cleaned = [(who, verb, body) for who, verb, body in cleaned if len(body) >= 3]
        if not cleaned:
            continue
        who = cleaned[0][0]
        lowered = who.lower()
        if lowered == "you":
            role = "self"
        elif lowered == tav.lower():
            role = "tav"
        elif lowered in party_lower:
            role = "party"
        else:
            role = "npc"
            if not options.get("include_npc_lines", True) or distance is None or distance > npc_distance:
                continue
        bodies = " ".join(body for _, _, body in cleaned)
        if len(bodies) < 20:
            continue
        line = format_parts(cleaned, name, limit)
        if any(p.search(line) for p in compiled["forget"]):
            continue
        words = word_set(bodies)
        names = name_set(bodies)
        score = score_line(role, bodies, compiled["important"], party_lower, compiled["minor"])
        duplicate = None
        for other in recent_words.get(lowered, [])[-300:]:
            union = len(words | other["words"]) or 1
            # Same line again, give or take a typo, and about the same people and places.
            if names == other["names"] and len(words & other["words"]) / union >= 0.88:
                duplicate = other
                break
        if duplicate is not None:
            if score > duplicate["score"]:
                duplicate.update(score=score, line=line, words=words)
            continue
        record = {"order": len(candidates), "score": score, "line": line, "words": words, "names": names}
        candidates.append(record)
        recent_words.setdefault(lowered, []).append(record)
    if not candidates:
        return [], 0
    count = len(candidates)
    for record in candidates:  # newer memories get a small edge
        position = record["order"] / max(1, count - 1)
        record["priority"] = record["score"] + (6 if position >= 0.75 else 3 if position >= 0.5 else 0)
    budget = int(options.get("moments_chars") or 4000)
    chosen, used = [], 0
    for record in sorted(candidates, key=lambda r: (-r["priority"], -r["order"])):
        cost = len(record["line"]) + 3
        if used + cost > budget:
            continue
        chosen.append(record)
        used += cost
    chosen.sort(key=lambda r: r["order"])
    return [r["line"] for r in chosen], count


def build_timeline(tav: str, entries: list, options: dict) -> list[str]:
    party_lower = {n.lower() for n in options["watch"]} | {tav.lower(), "you", "someone"}
    items = []  # [text, location, kind]
    battle = None
    last_time = None

    def close_battle():
        nonlocal battle
        if battle is None:
            return
        foes = battle["foes"]
        if not battle["real"]:  # healing, buffs or sparring outside combat: not a fight
            battle = None
            return
        if foes:
            # The log does not say who was friend or foe (tieflings fought beside you at the gate).
            shown = foes[:4]
            text = "Battle involving " + (", ".join(shown[:-1]) + " and " + shown[-1] if len(shown) > 1 else shown[0])
            if len(foes) > 4:
                text += " and others"
        else:
            text = "A battle"
        if items and items[-1][2] == "battle" and items[-1][3] == text and items[-1][1] == battle["location"]:
            items[-1][4] += 1
        else:
            items.append([text, battle["location"], "battle", text, 1])
        battle = None

    for stamp, game_time, distance, location, text in entries:
        moment = game_time or parse_time(stamp)
        if battle is not None and last_time is not None and moment and abs(moment - last_time) > BATTLE_GAP_SECONDS:
            close_battle()
        if moment:
            last_time = moment
        kind, atoms = parse_entry(text)
        if kind != "event":
            continue
        for atom in atoms:
            if atom.lower().startswith("relationship note"):
                continue  # the app's own relationship bookkeeping, already on the card
            milestone = None
            for pattern, template in (
                (LEVEL_UP, "{who} grew more capable (level up)"),
                (RAISED, "{who} used Raise Dead"),
                (DIED, "{who} died"),
                (DOWNED, "{who} was knocked out"),
                (JOINED, "{who} joined the party"),
                (LEFT_PARTY, "{who} left the party"),
            ):
                match = pattern.match(atom)
                if match:
                    who = match.group("who").strip()
                    if len(who) <= 40 and ":" not in who and '"' not in who:
                        milestone = template.format(who=who)
                    break
            if milestone is None and LONG_REST.search(atom):
                milestone = "The party took a long rest"
            if milestone:
                close_battle()
                if not (items and items[-1][0] == milestone):
                    items.append([milestone, location, "milestone", milestone, 1])
                continue
            if COMBAT.search(atom):
                if battle is None:
                    battle = {"foes": [], "location": location, "real": False}
                if IN_BATTLE.search(atom):
                    battle["real"] = True
                match = COMBATANT.match(atom)
                if match:
                    who = match.group("who").strip()
                    if who.lower() not in party_lower and who not in battle["foes"]:
                        battle["foes"].append(who)
    close_battle()

    lines, previous_location = [], None
    for text, location, kind, _, count in items:
        if count > 1:
            text += f" ({count} fights)"
        if location and location != previous_location:
            text = f"[{location}] {text}"
            previous_location = location
        lines.append(text)
    budget = int(options.get("timeline_chars") or 1000)
    kept, used = [], 0
    for line in reversed(lines):
        if used + len(line) + 3 > budget:
            break
        kept.append(line)
        used += len(line) + 3
    kept.reverse()
    hidden = len(lines) - len(kept)
    if hidden:
        kept.insert(0, f"({hidden} earlier events not listed)")
    return kept


def earlier_notes(biography: str) -> str:
    """The part of the biography this program did not write."""
    text = str(biography or "")
    for marker in (MARK_EARLIER, OLD_MARK_STORY):
        match = re.search(r"(?m)^" + re.escape(marker) + r"[ \t]*\r?$", text)
        if match:
            return text[match.end():].strip()
    stripped = text.lstrip()
    if stripped.startswith(("### Keep", MARK_PINS, MARK_TIMELINE, MARK_MOMENTS)):
        return ""
    return text.strip()


def apply_fixes(text: str, pairs) -> str:
    for pair in pairs or []:
        if not isinstance(pair, (list, tuple)) or len(pair) != 2:
            continue
        old, new = pair
        if not isinstance(old, str) or not isinstance(new, str) or not old:
            continue
        for variant in (old, old.replace("'", "’")):
            if variant in text:
                text = text.replace(variant, new)
                break
    return text


def render(name: str, tav: str, card: dict, store: dict, options: dict, pins: dict, compiled: dict) -> tuple[str, dict]:
    entries = prepared_entries(store["characters"].get(name, {}), compiled["tags"])
    moments, candidates = build_moments(name, tav, card, entries, options, compiled)
    timeline = build_timeline(tav, entries, options)
    base = apply_fixes(earlier_notes(card.get("dynamic_biography") or ""), (options.get("fixes") or {}).get(name))
    pinned = []
    for line in pins.get(name) or []:
        cleaned = flat(line)
        if cleaned and cleaned not in pinned:
            pinned.append(cleaned)
    parts = []
    if pinned:
        parts += [MARK_PINS] + [f"- {line}" for line in pinned] + [""]
    if timeline:
        parts += [MARK_TIMELINE] + [f"- {line}" for line in timeline] + [""]
    if moments:
        parts += [MARK_MOMENTS, "(Older moments that are no longer in the recent chat log, oldest first.)"]
        parts += [f"- {line}" for line in moments] + [""]
    if base:
        parts += [MARK_EARLIER, base]
    text = "\n".join(parts).rstrip() + "\n"
    stats = {"stored": len(entries), "candidates": candidates, "moments": len(moments), "timeline": len(timeline), "pins": len(pinned), "chars": len(text)}
    return text, stats


def compile_all(options: dict) -> dict:
    return {
        "ignore": compile_patterns(options.get("ignore_patterns")),
        "forget": compile_patterns(options.get("forget_patterns")),
        "important": [str(w) for w in options.get("important_words") or [] if str(w).strip()],
        "minor": [str(w) for w in options.get("minor_words") or [] if str(w).strip()],
        "tags": compile_patterns(options.get("name_tags")),
    }


def strip_tags(text: str, tags) -> str:
    """Cut the extra lines the game adds to some names (see DEFAULT_NAME_TAGS)."""
    for pattern in tags or []:
        text = pattern.sub("", text)
    return text


def prepared_entries(bucket: dict, tags) -> list:
    """Archive entries, oldest first, names cleaned; the same line saved before and after cleaning counts once."""
    ordered = sorted(bucket.get("entries", {}).values(), key=lambda e: (parse_time(e[0]), e[1]))
    seen, out = set(), []
    for stamp, game_time, distance, location, text in ordered:
        text = strip_tags(text, tags)
        key = (stamp, norm(text))
        if key in seen:
            continue
        seen.add(key)
        out.append([stamp, game_time, distance, location, text])
    return out


# --------------------------------------------------------------------------- #
# writing cards (only while the app is closed)
# --------------------------------------------------------------------------- #

def app_running(options: dict) -> bool:
    names = [str(n).lower() for n in options.get("app_process_names") or [] if str(n).strip()]
    if not names:
        return False
    try:
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        output = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True, text=True,
                                timeout=20, creationflags=flags).stdout.lower()
    except (OSError, subprocess.SubprocessError):
        return True  # cannot tell: play safe and do not write cards
    return any(f'"{name}"' in output for name in names)


def running_app_path(options: dict) -> str:
    for name in options.get("app_process_names") or []:
        stem = Path(str(name)).stem
        try:
            flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            out = subprocess.run(
                ["powershell", "-NoProfile", "-Command",
                 f"(Get-Process -Name '{stem}' -ErrorAction SilentlyContinue | Select-Object -First 1).Path"],
                capture_output=True, text=True, timeout=30, creationflags=flags,
            ).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            out = ""
        if out and out.lower().endswith(".exe") and Path(out).exists():
            return out
    return ""


def old_consolidator_active(app_root: Path, tav: str) -> bool:
    path = tav_root(app_root, tav) / OLD_LOG
    try:
        return time.time() - path.stat().st_mtime < 90
    except OSError:
        return False


def backup_card(path: Path, folder: Path) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / path.name
    if not target.exists():
        shutil.copy2(path, target)


def prune_backups(root: Path, keep: int) -> None:
    folders = sorted([p for p in root.glob("*") if p.is_dir()], key=lambda p: p.name)
    for old in folders[: max(0, len(folders) - max(1, keep))]:
        shutil.rmtree(old, ignore_errors=True)


def ensure_guidance(card: dict, extra: str) -> bool:
    extra = flat(extra)
    if not extra:
        return False
    current = card.get("roleplay_guidance") or ""
    if extra in current:
        return False
    card["roleplay_guidance"] = (current.rstrip() + (" " if current.strip() else "") + extra).strip()
    return True


def rewrite_log(card: dict, pairs, tags=()) -> bool:
    changed = False
    for item in card.get("chat_action_log") or []:
        if isinstance(item, dict):
            text = item.get("text") or ""
            updated = strip_tags(apply_fixes(text, pairs), tags)
            if updated != text:
                item["text"] = updated
                changed = True
    return changed


def apply_memory(app_root: Path, tav: str, options: dict, pins: dict, store: dict, log: Log) -> bool:
    if app_running(options):
        log("the BG3 AI app is open, so cards were not changed (it would overwrite them). Memory is written when it closes.")
        return False
    if old_consolidator_active(app_root, tav):
        log("memory_consolidator.py is still running. Close its window first; both programs would fight over the cards.")
        return False
    compiled = compile_all(options)
    backups = keeper_root(app_root, tav) / "backups"
    folder = backups / datetime.now().strftime("%Y%m%d-%H%M%S")
    results = []
    wrote = False
    for name in options["watch"]:
        path = card_path(app_root, tav, name)
        if path is None:
            continue
        try:
            card = read_json(path)
        except (OSError, ValueError) as exc:
            results.append(f"{name}: unreadable ({exc})")
            continue
        if not isinstance(card, dict):
            continue
        before = json.dumps(card, ensure_ascii=False, sort_keys=True)
        if rewrite_log(card, (options.get("log_rewrites") or {}).get(name), compiled["tags"]):
            absorb_card(card, store["characters"].setdefault(name, {}))
        ensure_guidance(card, (options.get("guidance") or {}).get(name) or "")
        if options.get("disable_ai_consolidation") and card.get("consolidation_enabled") is not False:
            card["consolidation_enabled"] = False
        text, stats = render(name, tav, card, store, options, pins, compiled)
        card["dynamic_biography"] = text
        if json.dumps(card, ensure_ascii=False, sort_keys=True) == before:
            results.append(f"{name}: unchanged")
            continue
        backup_card(path, folder)
        write_json(path, card)
        wrote = True
        results.append(f"{name}: {stats['moments']} moments, {stats['timeline']} events, {stats['pins']} pins")
    if wrote:
        prune_backups(backups, int(options.get("backups_to_keep") or 10))
    store["applied_at"] = now_stamp()
    store["applied_inputs"] = inputs_fingerprint(options, pins, store)
    log("memory written: " + (" | ".join(results) if results else "no watched cards found"))
    return True


def inputs_fingerprint(options: dict, pins: dict, store: dict) -> str:
    counts = {n: len(b.get("entries", {})) for n, b in store.get("characters", {}).items()}
    return short_hash(json.dumps([VERSION, options, pins, counts], sort_keys=True, ensure_ascii=False))


# --------------------------------------------------------------------------- #
# runs
# --------------------------------------------------------------------------- #

class Session:
    def __init__(self, app_root: Path):
        self.app_root = app_root
        self.tav = active_tav(app_root)
        root = keeper_root(app_root, self.tav)
        self.log = Log(root / "keeper.log")
        self.store_path = root / "memory.json"
        self.options, self.pins = load_options_and_pins(app_root, self.tav, self.log)
        store = read_json(self.store_path)
        if not isinstance(store, dict) or store.get("tav") != self.tav:
            store = {"version": 1, "tav": self.tav, "characters": {}}
        store.setdefault("characters", {})
        self.store = store

    def reload_inputs(self) -> None:
        try:
            self.options, self.pins = load_options_and_pins(self.app_root, self.tav, self.log)
        except InputError as exc:
            self.log(f"{exc} Until then the version read earlier is used.")

    def save_store(self) -> None:
        trim_store(self.store)
        write_json(self.store_path, self.store)

    def harvest(self) -> int:
        added = harvest(self.app_root, self.tav, self.options, self.store, self.log)
        if added:
            self.save_store()
        return added

    def apply(self) -> bool:
        done = apply_memory(self.app_root, self.tav, self.options, self.pins, self.store, self.log)
        self.save_store()
        return done

    def needs_apply(self) -> bool:
        return self.store.get("applied_inputs") != inputs_fingerprint(self.options, self.pins, self.store)

    def remember_app_path(self) -> None:
        if self.options.get("app_path"):
            return
        path = running_app_path(self.options)
        if path:
            self.options["app_path"] = path
            options_path = keeper_root(self.app_root, self.tav) / "options.json"
            try:
                saved = read_json(options_path)
            except (OSError, ValueError):
                saved = None  # options.json has a typo: remember it for this run only
            if isinstance(saved, dict):
                saved["app_path"] = path
                write_json(options_path, saved, pretty=True)
            self.log(f"remembered where the app is: {path}")


def launch_app(path: str, log: Log) -> bool:
    if not path or not Path(path).exists():
        return False
    flags = getattr(subprocess, "DETACHED_PROCESS", 0) | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
    subprocess.Popen([path], cwd=str(Path(path).parent), creationflags=flags, close_fds=True)
    log(f"opened the BG3 AI app: {path}")
    return True


def wait_for_close(session: Session, interval: float) -> None:
    """Read cards while the app runs; return once it has been closed for a moment."""
    closed_checks = 0
    while True:
        try:
            session.harvest()
            if session.options.get("app_path") == "":
                session.remember_app_path()
        except Exception as exc:  # one bad pass must not lose the write at the end
            session.log(f"pass failed: {exc}")
        if app_running(session.options):
            closed_checks = 0
        else:
            closed_checks += 1
            if closed_checks >= 2:
                return
            time.sleep(5)
            continue
        time.sleep(interval)


def run_launch(session: Session, open_app: bool = True) -> int:
    log = session.log
    session.harvest()
    interval = max(5.0, float(session.options.get("interval_seconds") or 20))
    if app_running(session.options):
        log("the BG3 AI app is already open. Memory is read now and written when you close the app.")
        session.remember_app_path()
    else:
        session.apply()
        if not open_app:
            log("not opening the app (--no-open).")
            return 0
        if not launch_app(session.options.get("app_path") or "", log):
            log("open the BG3 AI app now. (Its location is learned the first time it is open while this window runs.)")
        started = time.time()
        while not app_running(session.options):
            if time.time() - started > 600:
                log("the app did not open within 10 minutes. Stopping.")
                return 0
            time.sleep(3)
        session.remember_app_path()
    log("keeping memory while you play. Leave this window open; it closes after the app does.")
    wait_for_close(session, interval)
    time.sleep(3)  # let the app finish its last saves
    session.reload_inputs()
    session.harvest()
    session.apply()
    log("done. Memory is saved for the next time you open the app.")
    return 0


def run_watch(session: Session, max_passes: int = 0) -> int:
    passes = 0
    while True:
        try:
            session.reload_inputs()
            session.harvest()
            running = app_running(session.options)
            if not running and session.needs_apply():
                session.apply()
            elif running and session.options.get("app_path") == "":
                session.remember_app_path()
        except Exception as exc:  # keep the background loop alive
            session.log(f"pass failed: {exc}")
        passes += 1
        if max_passes and passes >= max_passes:
            return 0
        time.sleep(max(5.0, float(session.options.get("interval_seconds") or 20)))


def run_preview(session: Session, name: str | None) -> int:
    session.harvest()
    compiled = compile_all(session.options)
    names = [name] if name else session.options["watch"]
    for character in names:
        path = card_path(session.app_root, session.tav, character)
        if path is None:
            print(f"== {character}: no card")
            continue
        card = read_json(path)
        text, stats = render(character, session.tav, card, session.store, session.options, session.pins, compiled)
        print(f"== {character}: {stats}")
        if name:
            print(text)
    return 0


def run_status(session: Session) -> int:
    session.harvest()
    compiled = compile_all(session.options)
    print(f"Tav: {session.tav} | last written: {session.store.get('applied_at', 'never')} | app open: {app_running(session.options)}")
    for character in session.options["watch"]:
        path = card_path(session.app_root, session.tav, character)
        if path is None:
            continue
        card = read_json(path)
        _, stats = render(character, session.tav, card, session.store, session.options, session.pins, compiled)
        print(f"  {character:<14} archive {stats['stored']:>5} lines | remembers {stats['moments']:>3} older moments "
              f"(of {stats['candidates']}) | {stats['timeline']:>2} timeline lines | {stats['pins']} pins | {stats['chars']} chars")
    return 0


def main(argv: list[str]) -> int:
    try:
        sys.stdout.reconfigure(errors="replace")
    except AttributeError:
        pass
    parser = argparse.ArgumentParser(description="Long-term BG3 AI character memory without a language model.")
    parser.add_argument("--root", default=str(default_root()), help="BG3-AI-App userdata folder.")
    parser.add_argument("--launch", action="store_true", help="Write memory, open the app, write again after it closes.")
    parser.add_argument("--no-open", action="store_true", help="With --launch: write memory but do not open the app.")
    parser.add_argument("--once", action="store_true", help="Write memory now. The app must be closed.")
    parser.add_argument("--preview", nargs="?", const="", metavar="NAME", help="Show what a character would remember. Changes no card.")
    parser.add_argument("--status", action="store_true", help="Short summary per character. Changes no card.")
    parser.add_argument("--max-passes", type=int, default=0, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    session = Session(Path(args.root))
    session.log(f"memory keeper {VERSION} for {session.tav}")
    if args.preview is not None:
        return run_preview(session, args.preview or None)
    if args.status:
        return run_status(session)
    if args.once:
        session.harvest()
        return 0 if session.apply() else 1
    if args.launch:
        return run_launch(session, open_app=not args.no_open)
    return run_watch(session, args.max_passes)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(0)
    except (InputError, FileNotFoundError, RuntimeError) as problem:
        print(f"\n{problem}\n")
        sys.exit(2)
