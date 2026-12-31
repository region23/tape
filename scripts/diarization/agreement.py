"""Pairwise agreement of two diarizations of one recording, without ground truth."""
from collections import Counter


def _maximum_weight(weights):
    """Rectangular Hungarian assignment, O(rows² × columns) with rows <= columns."""
    if not weights or not weights[0]:
        return 0
    if len(weights) > len(weights[0]):
        weights = list(zip(*weights))
    # Minimize negative co-speech. Column zero starts each augmenting path.
    n, m = len(weights), len(weights[0])
    u, v = [0] * (n + 1), [0] * (m + 1)
    owner, previous = [0] * (m + 1), [0] * (m + 1)
    for row in range(1, n + 1):
        owner[0] = row
        col = 0
        seen = set()
        slack = [float("inf")] * (m + 1)
        while owner[col]:
            seen.add(col)
            i = owner[col]
            next_col = 0
            for j in range(1, m + 1):
                if j in seen:
                    continue
                cost = -weights[i - 1][j - 1] - u[i] - v[j]
                if cost < slack[j]:
                    slack[j], previous[j] = cost, col
                if slack[j] < slack[next_col]:
                    next_col = j
            delta = slack[next_col]
            for j in range(m + 1):
                if j in seen:
                    u[owner[j]] += delta
                    v[j] -= delta
                else:
                    slack[j] -= delta
            col = next_col
        while col:
            owner[col] = owner[previous[col]]
            col = previous[col]
    return sum(weights[owner[j] - 1][j - 1] for j in range(1, m + 1) if owner[j])


def agreement(reference, hypothesis, *, inside_reference=False):
    """Additive sample counts for two lists of (start, end, label) from read_rttm.

    Map labels one-to-one once per recording. Sum counts across recordings before
    computing 2*matched/(duration_a+duration_b) or speech_both/speech_either.
    The former measures speaker agreement, the latter speech activity IoU.
    Set inside_reference only for sparse hints. It masks out all other time.
    """
    events = []
    labels = [{}, {}]
    for side, turns in enumerate((reference, hypothesis)):
        for start, end, label in turns:
            i = labels[side].setdefault(label, len(labels[side]))
            events.extend(((start, side, i, 1), (end, side, i, -1)))
    weights = [[0] * len(labels[1]) for _ in labels[0]]
    a, b = Counter(), Counter()
    duration_a = duration_b = shared = both = either = last = 0
    for now, side, index, delta in sorted(events):
        length = now - last
        if length and (not inside_reference or a):
            duration_a += length * len(a)
            duration_b += length * len(b)
            shared += length * min(len(a), len(b))
            if a or b:
                either += length
            if a and b:
                both += length
                for i in a:
                    for j in b:
                        weights[i][j] += length
        # A speaker can have duplicate or overlapping turns on the same side.
        active = b if side else a
        active[index] += delta
        if not active[index]:
            del active[index]
        last = now
    return dict(duration_a=duration_a, duration_b=duration_b,
                matched=_maximum_weight(weights), shared=shared,
                speech_both=both, speech_either=either)
