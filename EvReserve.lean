/-
Conflict check for reservations on a single charger.

Closed intervals use integer endpoints. Every reservation has positive duration (s < e).
The request is also a closed interval [qs, qe], with qs < qe.
The conflict predicate is the strict cross: I.s < qe and qs < I.e.
Sharing only one endpoint is not a conflict.

The corrected algorithm has three clauses:
1. Latest start L among s ≤ qs; reject when qs < L.e.
2. Earliest end R among e ≥ qe; reject when R.s < qe.
3. Earliest start M among s > qs; reject when M.e < qe.
The third clause catches a request that contains an existing reservation entirely.
-/

namespace EvReserve

structure Slot where
  s : Int
  e : Int
  deriving DecidableEq, Repr

abbrev Valid (I : Slot) : Prop := I.s < I.e

def QueryOverlap (I : Slot) (qs qe : Int) : Prop :=
  I.s < qe ∧ qs < I.e

def Disjoint (I J : Slot) : Prop :=
  I.e ≤ J.s ∨ J.e ≤ I.s

def Pairwise (xs : List Slot) : Prop :=
  ∀ I J, I ∈ xs → J ∈ xs → I ≠ J → Disjoint I J

def IsMaxStart (xs : List Slot) (qs : Int) (L : Slot) : Prop :=
  L ∈ xs ∧ L.s ≤ qs ∧ ∀ J, J ∈ xs → J.s ≤ qs → J.s ≤ L.s

def IsMinEnd (xs : List Slot) (qe : Int) (R : Slot) : Prop :=
  R ∈ xs ∧ qe ≤ R.e ∧ ∀ J, J ∈ xs → qe ≤ J.e → R.e ≤ J.e

def IsMinStartAfter (xs : List Slot) (qs : Int) (M : Slot) : Prop :=
  M ∈ xs ∧ qs < M.s ∧ ∀ J, J ∈ xs → qs < J.s → M.s ≤ J.s

/-- The original two steps. They miss qs < s and e < qe. -/
def OldRejects (xs : List Slot) (qs qe : Int) : Prop :=
  (∃ L, IsMaxStart xs qs L ∧ qs < L.e) ∨
  (∃ R, IsMinEnd xs qe R ∧ R.s < qe)

/-- Rejection condition after the third clause is added. -/
def Rejects (xs : List Slot) (qs qe : Int) : Prop :=
  (∃ L, IsMaxStart xs qs L ∧ qs < L.e) ∨
  (∃ R, IsMinEnd xs qe R ∧ R.s < qe) ∨
  (∃ M, IsMinStartAfter xs qs M ∧ M.e < qe)

def SomeOverlap (xs : List Slot) (qs qe : Int) : Prop :=
  ∃ I, I ∈ xs ∧ QueryOverlap I qs qe

/- An extreme value exists, by induction on the list length. Weights s, -e, and -s match the three lookups. -/

theorem exists_list_max (k : Slot → Int) :
    ∀ xs, xs ≠ [] → ∃ L, L ∈ xs ∧ ∀ J, J ∈ xs → k J ≤ k L := by
  intro xs
  induction xs with
  | nil =>
      intro hne
      exact absurd rfl hne
  | cons A t ih =>
      intro _
      by_cases ht : t = []
      · subst ht
        refine ⟨A, List.mem_cons_self, ?_⟩
        intro J hJ
        rcases List.mem_cons.mp hJ with rfl | hnil
        · exact Int.le_rfl
        · cases hnil
      · obtain ⟨L, hLmem, hLmax⟩ := ih ht
        by_cases hcmp : k L < k A
        · refine ⟨A, List.mem_cons_self, ?_⟩
          intro J hJ
          rcases List.mem_cons.mp hJ with rfl | hJt
          · exact Int.le_rfl
          · exact Int.le_trans (hLmax J hJt) (Int.le_of_lt hcmp)
        · refine ⟨L, List.mem_cons_of_mem A hLmem, ?_⟩
          intro J hJ
          rcases List.mem_cons.mp hJ with rfl | hJt
          · exact Int.not_lt.mp hcmp
          · exact hLmax J hJt

def keepStartLe (qs : Int) : List Slot → List Slot
  | [] => []
  | I :: t => if I.s ≤ qs then I :: keepStartLe qs t else keepStartLe qs t

def keepEndGe (qe : Int) : List Slot → List Slot
  | [] => []
  | I :: t => if qe ≤ I.e then I :: keepEndGe qe t else keepEndGe qe t

def keepStartGt (qs : Int) : List Slot → List Slot
  | [] => []
  | I :: t => if qs < I.s then I :: keepStartGt qs t else keepStartGt qs t

theorem mem_keepStartLe (qs : Int) (I : Slot) :
    ∀ xs, I ∈ keepStartLe qs xs ↔ I ∈ xs ∧ I.s ≤ qs := by
  intro xs
  induction xs with
  | nil =>
      constructor
      · intro h
        cases h
      · intro h
        cases h.1
  | cons A t ih =>
      by_cases hA : A.s ≤ qs
      · have heq : keepStartLe qs (A :: t) = A :: keepStartLe qs t := by
          simp only [keepStartLe, ite_eq_left hA]
        rw [heq]
        constructor
        · intro h
          rcases List.mem_cons.mp h with rfl | hrest
          · exact ⟨List.mem_cons_self, hA⟩
          · rcases (ih.mp hrest) with ⟨hmem, hs⟩
            exact ⟨List.mem_cons_of_mem A hmem, hs⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact List.mem_cons_self
          · exact List.mem_cons_of_mem A (ih.mpr ⟨hrest, h.2⟩)
      · have heq : keepStartLe qs (A :: t) = keepStartLe qs t := by
          simp only [keepStartLe, ite_eq_right hA]
        rw [heq]
        constructor
        · intro h
          rcases ih.mp h with ⟨hmem, hs⟩
          exact ⟨List.mem_cons_of_mem A hmem, hs⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact absurd h.2 hA
          · exact ih.mpr ⟨hrest, h.2⟩

theorem mem_keepEndGe (qe : Int) (I : Slot) :
    ∀ xs, I ∈ keepEndGe qe xs ↔ I ∈ xs ∧ qe ≤ I.e := by
  intro xs
  induction xs with
  | nil =>
      constructor
      · intro h
        cases h
      · intro h
        cases h.1
  | cons A t ih =>
      by_cases hA : qe ≤ A.e
      · have heq : keepEndGe qe (A :: t) = A :: keepEndGe qe t := by
          simp only [keepEndGe, ite_eq_left hA]
        rw [heq]
        constructor
        · intro h
          rcases List.mem_cons.mp h with rfl | hrest
          · exact ⟨List.mem_cons_self, hA⟩
          · rcases ih.mp hrest with ⟨hmem, he⟩
            exact ⟨List.mem_cons_of_mem A hmem, he⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact List.mem_cons_self
          · exact List.mem_cons_of_mem A (ih.mpr ⟨hrest, h.2⟩)
      · have heq : keepEndGe qe (A :: t) = keepEndGe qe t := by
          simp only [keepEndGe, ite_eq_right hA]
        rw [heq]
        constructor
        · intro h
          rcases ih.mp h with ⟨hmem, he⟩
          exact ⟨List.mem_cons_of_mem A hmem, he⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact absurd h.2 hA
          · exact ih.mpr ⟨hrest, h.2⟩

theorem mem_keepStartGt (qs : Int) (I : Slot) :
    ∀ xs, I ∈ keepStartGt qs xs ↔ I ∈ xs ∧ qs < I.s := by
  intro xs
  induction xs with
  | nil =>
      constructor
      · intro h
        cases h
      · intro h
        cases h.1
  | cons A t ih =>
      by_cases hA : qs < A.s
      · have heq : keepStartGt qs (A :: t) = A :: keepStartGt qs t := by
          simp only [keepStartGt, ite_eq_left hA]
        rw [heq]
        constructor
        · intro h
          rcases List.mem_cons.mp h with rfl | hrest
          · exact ⟨List.mem_cons_self, hA⟩
          · rcases ih.mp hrest with ⟨hmem, hs⟩
            exact ⟨List.mem_cons_of_mem A hmem, hs⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact List.mem_cons_self
          · exact List.mem_cons_of_mem A (ih.mpr ⟨hrest, h.2⟩)
      · have heq : keepStartGt qs (A :: t) = keepStartGt qs t := by
          simp only [keepStartGt, ite_eq_right hA]
        rw [heq]
        constructor
        · intro h
          rcases ih.mp h with ⟨hmem, hs⟩
          exact ⟨List.mem_cons_of_mem A hmem, hs⟩
        · intro h
          rcases List.mem_cons.mp h.1 with rfl | hrest
          · exact absurd h.2 hA
          · exact ih.mpr ⟨hrest, h.2⟩

theorem ne_nil_of_mem {α : Type} {a : α} {l : List α} (h : a ∈ l) : l ≠ [] := by
  intro hnil
  subst hnil
  cases h

theorem exists_maxStart {xs : List Slot} {qs : Int} {I : Slot}
    (hI : I ∈ xs) (hs : I.s ≤ qs) : ∃ L, IsMaxStart xs qs L := by
  have hmem : I ∈ keepStartLe qs xs := (mem_keepStartLe qs I xs).mpr ⟨hI, hs⟩
  have hne : keepStartLe qs xs ≠ [] := ne_nil_of_mem hmem
  obtain ⟨L, hLy, hmax⟩ := exists_list_max (fun S => S.s) (keepStartLe qs xs) hne
  have hLxs : L ∈ xs ∧ L.s ≤ qs := (mem_keepStartLe qs L xs).mp hLy
  refine ⟨L, hLxs.1, hLxs.2, ?_⟩
  intro J hJ hJs
  exact hmax J ((mem_keepStartLe qs J xs).mpr ⟨hJ, hJs⟩)

theorem exists_minEnd {xs : List Slot} {qe : Int} {I : Slot}
    (hI : I ∈ xs) (he : qe ≤ I.e) : ∃ R, IsMinEnd xs qe R := by
  have hmem : I ∈ keepEndGe qe xs := (mem_keepEndGe qe I xs).mpr ⟨hI, he⟩
  have hne : keepEndGe qe xs ≠ [] := ne_nil_of_mem hmem
  obtain ⟨R, hRy, hmax⟩ := exists_list_max (fun S => -S.e) (keepEndGe qe xs) hne
  have hRxs : R ∈ xs ∧ qe ≤ R.e := (mem_keepEndGe qe R xs).mp hRy
  refine ⟨R, hRxs.1, hRxs.2, ?_⟩
  intro J hJ hJe
  have hneg : -(J.e) ≤ -(R.e) := hmax J ((mem_keepEndGe qe J xs).mpr ⟨hJ, hJe⟩)
  omega

theorem exists_minStartAfter {xs : List Slot} {qs : Int} {I : Slot}
    (hI : I ∈ xs) (hs : qs < I.s) : ∃ M, IsMinStartAfter xs qs M := by
  have hmem : I ∈ keepStartGt qs xs := (mem_keepStartGt qs I xs).mpr ⟨hI, hs⟩
  have hne : keepStartGt qs xs ≠ [] := ne_nil_of_mem hmem
  obtain ⟨M, hMy, hmax⟩ := exists_list_max (fun S => -S.s) (keepStartGt qs xs) hne
  have hMxs : M ∈ xs ∧ qs < M.s := (mem_keepStartGt qs M xs).mp hMy
  refine ⟨M, hMxs.1, hMxs.2, ?_⟩
  intro J hJ hJs
  have hneg : -(J.s) ≤ -(M.s) := hmax J ((mem_keepStartGt qs J xs).mpr ⟨hJ, hJs⟩)
  omega

theorem start_injective
    {xs : List Slot} (hV : ∀ I ∈ xs, Valid I) (hD : Pairwise xs)
    {I J : Slot} (hI : I ∈ xs) (hJ : J ∈ xs) (hs : I.s = J.s) : I = J := by
  by_cases hne : I = J
  · exact hne
  · have hdisj := hD I J hI hJ hne
    have hIv : I.s < I.e := hV I hI
    have hJv : J.s < J.e := hV J hJ
    rcases hdisj with h1 | h2
    · exact False.elim <| by omega
    · exact False.elim <| by omega

/--
The three checks hold if and only if some reservation conflicts.
Soundness does not use pairwise disjointness. Completeness uses it to push a conflicting reservation onto the matching extreme.
-/
theorem rejects_iff_overlap
    {xs : List Slot} {qs qe : Int}
    (hV : ∀ I ∈ xs, Valid I)
    (hD : Pairwise xs)
    (hq : qs < qe) :
    Rejects xs qs qe ↔ SomeOverlap xs qs qe := by
  constructor
  · intro hR
    rcases hR with h1 | h2 | h3
    · rcases h1 with ⟨L, ⟨hmem, hLs, _⟩, hgt⟩
      exact ⟨L, hmem, by omega, hgt⟩
    · rcases h2 with ⟨R, ⟨hmem, hge, _⟩, hlt⟩
      exact ⟨R, hmem, hlt, by omega⟩
    · rcases h3 with ⟨M, ⟨hmem, hgt, _⟩, hlt⟩
      have hMv : M.s < M.e := hV M hmem
      exact ⟨M, hmem, by omega, by omega⟩
  · rintro ⟨I, hI, hIslt, hIegt⟩
    have hIv : I.s < I.e := hV I hI
    by_cases hleft : I.s ≤ qs
    · obtain ⟨L, hLmem, hLs, hLmax⟩ := exists_maxStart hI hleft
      have hEq : I = L := by
        by_cases hne : I = L
        · exact hne
        · have hdisj := hD I L hI hLmem hne
          have hIs_le : I.s ≤ L.s := hLmax I hI hleft
          have hLv : L.s < L.e := hV L hLmem
          rcases hdisj with h1 | h2
          · exact False.elim <| by omega
          · exact False.elim <| by omega
      subst hEq
      exact Or.inl ⟨I, ⟨⟨hI, hleft, hLmax⟩, hIegt⟩⟩
    · have hsgt : qs < I.s := Int.not_le.mp hleft
      by_cases hright : qe ≤ I.e
      · obtain ⟨R, hRmem, hRe, hRmin⟩ := exists_minEnd hI hright
        have hEq : I = R := by
          by_cases hne : I = R
          · exact hne
          · have hdisj := hD I R hI hRmem hne
            have hRe_le : R.e ≤ I.e := hRmin I hI hright
            have hRv : R.s < R.e := hV R hRmem
            rcases hdisj with h1 | h2
            · exact False.elim <| by omega
            · exact False.elim <| by omega
        subst hEq
        exact Or.inr <| Or.inl ⟨I, ⟨⟨hI, hright, hRmin⟩, hIslt⟩⟩
      · have hElt : I.e < qe := Int.not_le.mp hright
        obtain ⟨M, hMmem, hMs, hMmin⟩ := exists_minStartAfter hI hsgt
        have hMe : M.e < qe := by
          by_cases hEq : M = I
          · subst hEq
            exact hElt
          · have hdisj := hD I M hI hMmem (Ne.symm hEq)
            have hMs_le : M.s ≤ I.s := hMmin I hI hsgt
            have hMv : M.s < M.e := hV M hMmem
            rcases hdisj with h1 | h2
            · have hf : False := by omega
              cases hf
            · omega
        exact Or.inr <| Or.inr ⟨M, ⟨⟨hMmem, hMs, hMmin⟩, hMe⟩⟩

/- Concrete times are minutes from 0:00. 10:00 = 600, 10:30 = 630, 11:30 = 690, 12:00 = 720. -/

def containedSlot : Slot := { s := 630, e := 690 }

def leftTouch : Slot := { s := 480, e := 600 }

def leftIn : Slot := { s := 540, e := 630 }

def coverAll : Slot := { s := 540, e := 780 }

def rightAlign : Slot := { s := 630, e := 720 }

def rightOver : Slot := { s := 630, e := 780 }

def farRight : Slot := { s := 780, e := 840 }

theorem pairwise_singleton (I : Slot) : Pairwise [I] := by
  intro A B hA hB hne
  have hA' : A = I := List.mem_singleton.mp hA
  have hB' : B = I := List.mem_singleton.mp hB
  subst hA'
  subst hB'
  exact False.elim (hne rfl)

theorem valid_singleton (I : Slot) (h : Valid I) : ∀ J ∈ [I], Valid J := by
  intro J hJ
  have hJ' : J = I := List.mem_singleton.mp hJ
  subst hJ'
  exact h

theorem oldRejects_misses_contained :
    Valid containedSlot ∧
    SomeOverlap [containedSlot] 600 720 ∧
    ¬ OldRejects [containedSlot] 600 720 := by
  refine ⟨by decide, ⟨containedSlot, List.mem_singleton.mpr rfl, by decide, by decide⟩, ?_⟩
  intro h
  rcases h with h1 | h2
  · rcases h1 with ⟨L, ⟨hmem, hs, _⟩, _⟩
    have hL : L = containedSlot := List.mem_singleton.mp hmem
    subst hL
    rw [show containedSlot.s = 630 from rfl] at hs
    omega
  · rcases h2 with ⟨R, ⟨hmem, he, _⟩, _⟩
    have hR : R = containedSlot := List.mem_singleton.mp hmem
    subst hR
    rw [show containedSlot.e = 690 from rfl] at he
    omega

theorem contained_is_rejected :
    Rejects [containedSlot] 600 720 := by
  have h := rejects_iff_overlap
    (xs := [containedSlot]) (qs := 600) (qe := 720)
    (hV := valid_singleton containedSlot (by decide))
    (hD := pairwise_singleton containedSlot)
    (hq := by decide)
  apply h.mpr
  exact ⟨containedSlot, List.mem_singleton.mpr rfl, by decide, by decide⟩

theorem left_intrusion_rejected :
    Rejects [leftIn] 600 720 := by
  have h := rejects_iff_overlap
    (xs := [leftIn]) (qs := 600) (qe := 720)
    (hV := valid_singleton leftIn (by decide))
    (hD := pairwise_singleton leftIn)
    (hq := by decide)
  apply h.mpr
  exact ⟨leftIn, List.mem_singleton.mpr rfl, by decide, by decide⟩

theorem cover_rejected :
    Rejects [coverAll] 600 720 := by
  have h := rejects_iff_overlap
    (xs := [coverAll]) (qs := 600) (qe := 720)
    (hV := valid_singleton coverAll (by decide))
    (hD := pairwise_singleton coverAll)
    (hq := by decide)
  apply h.mpr
  exact ⟨coverAll, List.mem_singleton.mpr rfl, by decide, by decide⟩

theorem right_align_rejected :
    Rejects [rightAlign] 600 720 := by
  have h := rejects_iff_overlap
    (xs := [rightAlign]) (qs := 600) (qe := 720)
    (hV := valid_singleton rightAlign (by decide))
    (hD := pairwise_singleton rightAlign)
    (hq := by decide)
  apply h.mpr
  exact ⟨rightAlign, List.mem_singleton.mpr rfl, by decide, by decide⟩

theorem right_overhang_rejected :
    Rejects [rightOver] 600 720 := by
  have h := rejects_iff_overlap
    (xs := [rightOver]) (qs := 600) (qe := 720)
    (hV := valid_singleton rightOver (by decide))
    (hD := pairwise_singleton rightOver)
    (hq := by decide)
  apply h.mpr
  exact ⟨rightOver, List.mem_singleton.mpr rfl, by decide, by decide⟩

theorem adjacent_is_allowed :
    ¬ Rejects [leftTouch] 600 720 := by
  intro h
  have hover := (rejects_iff_overlap
    (xs := [leftTouch]) (qs := 600) (qe := 720)
    (hV := valid_singleton leftTouch (by decide))
    (hD := pairwise_singleton leftTouch)
    (hq := by decide)).mp h
  rcases hover with ⟨I, hI, _, hE⟩
  have hI' : I = leftTouch := List.mem_singleton.mp hI
  subst hI'
  rw [show leftTouch.e = 600 from rfl] at hE
  omega

theorem far_right_is_allowed :
    ¬ Rejects [farRight] 600 720 := by
  intro h
  have hover := (rejects_iff_overlap
    (xs := [farRight]) (qs := 600) (qe := 720)
    (hV := valid_singleton farRight (by decide))
    (hD := pairwise_singleton farRight)
    (hq := by decide)).mp h
  rcases hover with ⟨I, hI, hS, _⟩
  have hI' : I = farRight := List.mem_singleton.mp hI
  subst hI'
  rw [show farRight.s = 780 from rfl] at hS
  omega

end EvReserve
