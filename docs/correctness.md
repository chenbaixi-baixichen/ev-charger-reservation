# Correction and correctness proof for charger reservation checks

Times are integers. A closed interval `[s, e]` satisfies `s < e` (positive duration). The request is `[qs, qe]`, and `qs < qe`.

An existing reservation `I = [s, e]` conflicts with the request if and only if

```text
s < qe and qs < e
```

Sharing only one endpoint is not a conflict: when `e = qs` or `s = qe`, the two strict inequalities do not both hold. Existing reservations on the same charger are pairwise non-overlapping, meaning any two distinct reservations `A` and `B` satisfy `A.e ≤ B.s` or `B.e ≤ A.s`.

## The corrected algorithm

Three neighbor lookups run over the reservations already stored on that charger.

1. Among reservations with `s ≤ qs`, take the one with the greatest start, `L`. If `L` exists and `L.e > qs`, the slot cannot be reserved.
2. Among reservations with `e ≥ qe`, take the one with the least end, `R`. If `R` exists and `R.s < qe`, the slot cannot be reserved.
3. Among reservations with `s > qs`, take the one with the least start, `M`. If `M` exists and `M.e < qe`, the slot cannot be reserved.

If none of the three holds, the slot can be reserved.

Clause 3 is the only new check. It catches a request that contains some existing reservation entirely. The first two clauses keep the original algorithm.

Each lookup is one neighbor read on a sorted set. Clauses 1 and 3 order by start time. Clause 2 orders by end time.

## Theorem

Assume every reservation satisfies `s < e` and the stored reservations are pairwise non-overlapping. Then the three rejection conditions above hold if and only if some stored reservation conflicts with the request.

The corrected algorithm therefore does not mark a free interval as occupied, and it does not mark a conflicting interval as available.

## Why the old algorithm missed a case

After clause 3 is removed, the following data is wrongly treated as available.

- Existing `[10:30, 11:30]`
- Request `[10:00, 12:00]`

`10:30 ≤ 10:00` is false, so clause 1 has no candidate. `11:30 ≥ 12:00` is false, so clause 2 has no candidate. The two intervals still conflict from `10:30` to `11:30`. `oldRejects_misses_contained` in the Lean file fixes this counterexample. With clause 3 added, `M` is `[10:30, 11:30]`, `11:30 < 12:00`, and the slot is unavailable.

## Proof

### Lemma 1: an extreme value exists

Induct on the number of reservations.

Let `n` be the number of reservations. If at least one of them satisfies a decidable filter (for example `s ≤ qs`), then the finite nonempty set left after filtering contains one reservation that maximizes a given integer weight.

- When `n = 0` the set is empty, so the premise "at least one reservation" is false.
- Assume the claim holds when the count is less than `n`. Take one reservation `A`. If the rest is still nonempty after filtering, the induction hypothesis gives a maximum-weight `L` in the rest, and then `A` is compared with `L`. If the rest is empty after filtering, `A` is the only candidate.

Taking the weight to be `s`, `-e`, and `-s` gives the extremes the three lookups need:

- `L`, the greatest start among `s ≤ qs`, exists;
- `R`, the least end among `e ≥ qe`, exists;
- `M`, the least start among `s > qs`, exists.

### Lemma 2: positive duration and pairwise non-overlapping imply distinct start times

If `A.s = B.s` and `A.s < A.e`, `B.s < B.e`, then `A.s < B.e` and `B.s < A.e`, so the two intervals conflict. Under the theorem's assumptions, distinct reservations have distinct start times. End times are likewise distinct. An extreme, when it exists, is unique.

### Soundness: a rejection really is a conflict

Assume `qs < qe`.

- Clause 1 gives `L.s ≤ qs < L.e`. From `L.s ≤ qs < qe` we get `L.s < qe`. So `L` conflicts with the request.
- Clause 2 gives `R.s < qe ≤ R.e`. From `qs < qe ≤ R.e` we get `qs < R.e`. So `R` conflicts with the request.
- Clause 3 gives `qs < M.s < M.e < qe`. So `M.s < qe` and `qs < M.e`, and `M` conflicts with the request.

This direction uses only positive duration and `qs < qe`. It does not use pairwise non-overlapping.

### Completeness: a conflict makes at least one of the three clauses hold

Let `I` conflict with the request, that is `I.s < qe` and `qs < I.e`. Split on where `I` sits relative to the request.

**Case 1: `I.s ≤ qs`.** By lemma 1, a greatest-start `L` exists, and `I.s ≤ L.s ≤ qs`. The argument below shows `L = I`, so `qs < I.e` makes clause 1 hold.

If `L ≠ I`, the two intervals do not conflict, so `I.e ≤ L.s` or `L.e ≤ I.s`.

- If `I.e ≤ L.s`, then `L.s ≤ qs < I.e ≤ L.s`, a contradiction.
- If `L.e ≤ I.s`, then `L.s < L.e` and `I.s ≤ L.s` give `L.s < L.e ≤ I.s ≤ L.s`, a contradiction.

So `L = I`. A reservation that intrudes from the left, and a reservation that covers the whole request, both fall in this case.

**Case 2: `qs < I.s` and `I.e ≥ qe`.** By lemma 1, a least-end `R` exists, and `qe ≤ R.e ≤ I.e`. If `R ≠ I`:

- If `R.e ≤ I.s`, then `qe ≤ R.e ≤ I.s < qe`, a contradiction.
- If `I.e ≤ R.s`, then `R.s < R.e` and `R.e ≤ I.e` give `R.e ≤ I.e ≤ R.s < R.e`, a contradiction.

So `R = I`. The conflict assumption already gives `I.s < qe`, so clause 2 holds. A right end that aligns (`I.e = qe`) and a right end that overhangs (`I.e > qe`) both fall in this case.

**Case 3: `qs < I.s` and `I.e < qe`.** This is the case where the request contains the whole reservation. The candidate sets of the first two clauses do not include `I`. By lemma 1, a least-start `M` exists, and `qs < M.s ≤ I.s`.

- If `M = I`, then `M.e = I.e < qe`, so clause 3 holds.
- If `M ≠ I`, non-overlapping gives `I.e ≤ M.s` or `M.e ≤ I.s`. The first, together with `M.s ≤ I.s < I.e`, yields `I.s < I.s`, a contradiction. Therefore `M.e ≤ I.s`. Then `I.s < I.e < qe` gives `M.e < qe`, so clause 3 holds.

The three cases exhaust `I.s < qe ∧ qs < I.e`: first whether the start is at most `qs`, then whether the end reaches `qe`.

### Concrete times

Every request is `[10:00, 12:00]`.

| Existing reservation | Case | Result after the correction |
| --- | --- | --- |
| `[09:00, 10:30]` | Intrudes from the left, `s ≤ qs` | Clause 1 rejects: `10:30 > 10:00` |
| `[09:00, 13:00]` | Covers the whole request, `s ≤ qs` | Clause 1 rejects: `13:00 > 10:00` |
| `[10:30, 12:00]` | Right end aligned, `s > qs` and `e ≥ qe` | Clause 2 rejects: `10:30 < 12:00` |
| `[10:30, 13:00]` | Right end overhangs, `s > qs` and `e ≥ qe` | Clause 2 rejects: `10:30 < 12:00` |
| `[10:30, 11:30]` | Contained by the request, `qs < s` and `e < qe` | Clause 3 rejects: `11:30 < 12:00` |
| `[08:00, 10:00]` | Touches only at `10:00` | Can be reserved |
| `[13:00, 14:00]` | Lies entirely to the right of the request | Can be reserved |

## Formalization

The machine-checked proof is `EvReserve.lean` in the project root. The main theorem is `rejects_iff_overlap`: `Rejects` is the corrected three-clause check, and `SomeOverlap` is the existence of a conflicting reservation. The counterexample where the old algorithm misses a contained reservation is `oldRejects_misses_contained`.
