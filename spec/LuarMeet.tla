------------------------------ MODULE LuarMeet ------------------------------
\* Control of the in-person transfer, not the RaptorQ codec.
\*
\* Maps to core/src/ceremony.rs:
\*   skip                         a missed frame, a foreign code, or a size
\*                                that does not match the slider (ingest adds
\*                                nothing, so a block never becomes done)
\*   the ingest branch            Receiving::ingest of one new symbol
\*   shower_saved                 Showing::accept_check then finish_show
\*   scanner_saved                Receiving::accept_kept then finish_receive
\* The shower still advances, which is the next QR on the screen.
\* A chat is not written before every segment is done, and the scanner does
\* not write before the shower has accepted the check.
\*
\* Finite bound: 2 segments, 3 symbol ids, one symbol per tick.
\* What this does not cover: the bytes inside a symbol, camera blur, and a
\* crash after one phone has written and before the other has seen the mark.

EXTENDS Integers, FiniteSets

NEED == 2
SEGS == 0..1
SYM_N == 3

(* --algorithm Meet
variables
  seg = 0,
  sym = 0,
  got = [s \in SEGS |-> {}],
  done = [s \in SEGS |-> FALSE],
  shower_saved = FALSE,
  scanner_saved = FALSE

begin
Tick:
  while TRUE do
    with ns = (sym + 1) % SYM_N,
         nseg = IF (sym + 1) % SYM_N = 0 THEN (seg + 1) % 2 ELSE seg
    do
      either
        skip
      or
        if ~done[seg] then
          got[seg] := got[seg] \cup {sym};
          if Cardinality(got[seg]) >= NEED then
            done[seg] := TRUE
          else
            skip
          end if
        else
          skip
        end if
      or
        if \A s \in SEGS : done[s] then
          shower_saved := TRUE
        else
          skip
        end if
      or
        if shower_saved then
          scanner_saved := TRUE
        else
          skip
        end if
      end either;
      sym := ns;
      seg := nseg
    end with
  end while
end algorithm *)
\* BEGIN TRANSLATION
VARIABLES seg, sym, got, done, shower_saved, scanner_saved

vars == << seg, sym, got, done, shower_saved, scanner_saved >>

Init == (* Global variables *)
        /\ seg = 0
        /\ sym = 0
        /\ got = [s \in SEGS |-> {}]
        /\ done = [s \in SEGS |-> FALSE]
        /\ shower_saved = FALSE
        /\ scanner_saved = FALSE

Next == LET ns == (sym + 1) % SYM_N IN
          LET nseg == IF (sym + 1) % SYM_N = 0 THEN (seg + 1) % 2 ELSE seg IN
            /\ \/ /\ TRUE
                  /\ UNCHANGED <<got, done, shower_saved, scanner_saved>>
               \/ /\ IF ~done[seg]
                        THEN /\ got' = [got EXCEPT ![seg] = got[seg] \cup {sym}]
                             /\ IF Cardinality(got'[seg]) >= NEED
                                   THEN /\ done' = [done EXCEPT ![seg] = TRUE]
                                   ELSE /\ TRUE
                                        /\ done' = done
                        ELSE /\ TRUE
                             /\ UNCHANGED << got, done >>
                  /\ UNCHANGED <<shower_saved, scanner_saved>>
               \/ /\ IF \A s \in SEGS : done[s]
                        THEN /\ shower_saved' = TRUE
                        ELSE /\ TRUE
                             /\ UNCHANGED shower_saved
                  /\ UNCHANGED <<got, done, scanner_saved>>
               \/ /\ IF shower_saved
                        THEN /\ scanner_saved' = TRUE
                        ELSE /\ TRUE
                             /\ UNCHANGED scanner_saved
                  /\ UNCHANGED <<got, done, shower_saved>>
            /\ sym' = ns
            /\ seg' = nseg

Spec == Init /\ [][Next]_vars

\* END TRANSLATION

NotEarly == \A s \in SEGS : done[s] => Cardinality(got[s]) >= NEED

SymbolIds == \A s \in SEGS : got[s] \subseteq 0..(SYM_N - 1)

SavedMeansFull == shower_saved => \A s \in SEGS : done[s]

ScannerAfterShower == scanner_saved => shower_saved
=============================================================================
