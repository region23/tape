"""Aggregate text agreement on one ASR segment, without logging any text."""
import re
import unicodedata
from collections import Counter


def tokens(text):
    normalized = unicodedata.normalize("NFC", text).casefold().replace("ё", "е")
    return re.findall(r"[^\W_]+", normalized)


def _word(token, script):
    return len(token) >= 2 and token.isalpha() and all(
        unicodedata.name(c, "").startswith(script + " ") for c in token)


def mixed(text):
    words = tokens(text)
    return all(any(_word(w, script) for w in words) for script in ("CYRILLIC", "LATIN"))


def _distance(a, b):
    if len(a) < len(b):
        a, b = b, a
    previous = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            row.append(min(row[-1] + 1, previous[j] + 1, previous[j-1] + (x != y)))
        previous = row
    return previous[-1]


def _matches(words, phrases):
    """Consume the longest whole phrase at the leftmost available position."""
    counts = Counter()
    i = 0
    while i < len(words):
        for phrase in phrases:
            if words[i:i+len(phrase)] == phrase:
                counts[tuple(phrase)] += 1
                i += len(phrase)
                break
        else:
            i += 1
    return counts


def compare(reference, hypothesis, terms):
    """Token order affects edits and phrase matching. Hits use multiset overlap."""
    a, b = tokens(reference), tokens(hypothesis)
    result = dict(ref_words=len(a), edits=_distance(a, b), exact=int(a == b),
                  mixed=int(mixed(hypothesis)))
    phrases = sorted(filter(bool, map(tokens, terms)), key=len, reverse=True)
    latin = [Counter(w for w in words if _word(w, "LATIN")) for words in (a, b)]
    for key, (ref, hyp) in (("latin", latin), ("term", [_matches(w, phrases) for w in (a, b)])):
        result[key + "_ref"] = sum(ref.values())
        result[key + "_hits"] = sum((ref & hyp).values())
        result[key + "_extra"] = sum((hyp - ref).values())
    return result
