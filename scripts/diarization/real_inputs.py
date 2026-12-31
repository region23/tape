"""Read-only local fixtures. Paths, texts and PCM stay out of logs and result files."""
import json
import re
import subprocess
from dataclasses import dataclass
from pathlib import Path

from local import RATE, read_track


@dataclass
class Segment:
    start: float
    end: float
    text: str
    label: int = -1


@dataclass
class Track:
    case: str
    side: str
    path: Path
    references: list[list[Segment]]

    def decode(self):
        if self.side != "mix":
            return read_track(self.path)
        with self.path.open("rb") as stream:
            return subprocess.run([
                "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-f", "matroska",
                "-protocol_whitelist", "fd", "-fd", "0", "-i", "fd:", "-map", "0:a:0",
                "-ac", "1", "-ar", str(RATE), "-map_metadata", "-1", "-f", "s16le", "pipe:1"
            ], stdin=stream, capture_output=True, check=True, timeout=300).stdout


def regular(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing or linked input")
    return path


def timed_text(text):
    def seconds(stamp):
        h, m, s = stamp.split(":")
        return int(h)*3600 + int(m)*60 + float(s)

    stamp = r"(\d+:\d{2}:\d{2}\.\d+)"
    rows = []
    for line in text.splitlines():
        if line.strip():
            match = re.fullmatch(r"\[" + stamp + " - " + stamp + r"\]\s*(.+)", line.strip())
            if not match:
                raise ValueError("Expected timed text")
            a, b, words = match.groups()
            rows.append(Segment(seconds(a), seconds(b), words))
    return rows


def tracks(lokalbot, telemost):
    """Select paired LokalBot sessions over a minute, plus one webm and timed txt sidecars."""
    sessions = []
    for path in lokalbot.rglob("system.m4a"):
        folder = path.parent
        if not (folder/"mic.m4a").is_file() or not (folder/"transcript.json").is_file():
            continue
        rows = json.loads(regular(folder/"transcript.json").read_bytes())["segments"]
        duration = max((x["end"] for x in rows), default=0)
        if duration > 60:
            sessions.append((duration, folder, rows))
    if not 1 <= len(sessions) <= 25:
        raise ValueError("Expected one to 25 paired recordings")
    result = []
    for index, (_, folder, rows) in enumerate(sorted(sessions)):
        for side, filename in (("system", "system.m4a"), ("microphone", "mic.m4a")):
            labels, spans = {}, []
            for row in rows:
                a = row.get("attribution", {})
                if a.get("source") == side and a.get("method") == "diarization":
                    spans.append(Segment(row["start"], row["end"], row["text"],
                                         labels.setdefault(row["speaker"], len(labels))))
            result.append(Track(chr(65+index), side, regular(folder/filename), [spans]))
    if telemost:
        media, = telemost.rglob("*.webm")
        refs = sorted((regular(p) for p in telemost.rglob("*.txt")), key=lambda p: p.stat().st_size)
        if not refs:
            raise ValueError("Timed text missing")
        result.append(Track(chr(65+len(sessions)), "mix", regular(media),
                            [timed_text(p.read_text(encoding="utf-8-sig")) for p in refs]))
    return result
