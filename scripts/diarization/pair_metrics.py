"""Aggregate one-clip retrieval and verification against anonymous, unit-length vectors."""
from collections import Counter
from math import fsum, isclose
from statistics import median


def _roc(positive, negative):
    """Pool all probe/reference pairs, crossing the equal-error line within a tie group."""
    pos, neg = Counter(positive), Counter(negative)
    tp = fp = wins_twice = 0
    eer = None
    for score in sorted(pos.keys() | neg.keys(), reverse=True):
        hits, false = pos[score], neg[score]
        # A positive wins against all lower negatives and ties with this group.
        wins_twice += hits * (2 * (len(negative) - fp) - false)
        miss = 1 - tp / len(positive)
        alarm = fp / len(negative)
        tp += hits
        fp += false
        if eer is None and fp * len(positive) >= (len(positive) - tp) * len(negative):
            fraction = (miss - alarm) / (hits / len(positive) + false / len(negative))
            eer = alarm + fraction * false / len(negative)
    return wins_twice / (2 * len(positive) * len(negative)), eer


def _accept(ranked, minimum):
    # Mirror profiles.blood, including its initial runner-up for one candidate.
    best = ranked[0][0]
    second = ranked[1][0] if len(ranked) > 1 else -1.0
    return best >= minimum and best - second >= 0.10


def evaluate(gallery, probes, minimum=0.85):
    """Use one reference per label. Each probe must have a reference in this gallery.

    unknown_false simulates a missing speaker by removing the probe's own reference.
    The gate is for one clip, before Tape's consistency check across two clips.
    """
    labels = {label for label, _ in gallery}
    if len(labels) != len(gallery) or len(labels) < 2 or not probes:
        raise ValueError("Expected distinct references for at least two labels and nonempty probes")
    dimension = len(gallery[0][1])
    for label, vector in gallery + probes:
        if (label not in labels or len(vector) != dimension or
                not isclose(fsum(v * v for v in vector), 1.0, abs_tol=1e-5)):
            raise ValueError("Expected known labels and compatible unit vectors")

    positive, negative = [], []
    top1 = correct = wrong = unknown_false = 0
    pending = {}
    double = double_correct = double_wrong = double_unknown_false = 0
    for expected, probe in probes:
        ranked = []
        for label, reference in gallery:
            score = fsum(a * b for a, b in zip(probe, reference))
            (positive if label == expected else negative).append(score)
            ranked.append((score, label))
        ranked.sort(reverse=True)
        hit = ranked[0][1] == expected
        top1 += hit and ranked[0][0] > ranked[1][0]
        suggested = ranked[0][1] if _accept(ranked, minimum) else None
        impostors = [pair for pair in ranked if pair[1] != expected]
        unknown = impostors[0][1] if _accept(impostors, minimum) else None
        if suggested is not None:
            correct += hit
            wrong += not hit
        # Two separate clips must both pass and suggest the same label.
        if expected in pending:
            double += 1
            previous, other = pending.pop(expected)
            if previous == suggested and suggested is not None:
                double_correct += hit
                double_wrong += not hit
            double_unknown_false += unknown is not None and other == unknown
        else:
            pending[expected] = suggested, unknown
        unknown_false += unknown is not None

    auc, eer = _roc(positive, negative)
    return dict(n=len(probes), labels=len(labels), top1=top1, accepted=correct + wrong,
                correct=correct, wrong=wrong, unknown_false=unknown_false,
                pairs_pos=len(positive), pairs_neg=len(negative), auc=auc, eer=eer,
                pos_median=median(positive), neg_median=median(negative),
                double=double, double_correct=double_correct, double_wrong=double_wrong,
                double_unknown_false=double_unknown_false)
