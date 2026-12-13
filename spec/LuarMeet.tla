------------------------------ MODULE LuarMeet ------------------------------
\* Control of the in-person transfer, not the RaptorQ codec.
\*
\* Finite bound: 2 segments, 3 symbol ids, one symbol per tick.
\* The camera may miss the frame. A missed frame or a code from another
\* meeting adds nothing. A segment that is already stored ignores the rest
\* of the pass. Done means at least NEED distinct symbols were ingested.
\* The shower still advances, which is the next QR on the screen.

EXTENDS Integers, FiniteSets

NEED == 2
SEGS == 0..1
SYM_N == 3

(* --algorithm Meet
variables
  seg = 0,
  sym = 0,
  got = [s \in SEGS |-> {}],
  done = [s \in SEGS |-> FALSE]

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
          if Cardinality(got[seg] \cup {sym}) >= NEED then
            done[seg] := TRUE
          else
            skip
          end if
        else
          skip
        end if
      end either;
      sym := ns;
      seg := nseg
    end with
  end while
end algorithm *)
\* BEGIN TRANSLATION (chksum(pcal) = "16b17f5a" /\ chksum(tla) = "8f6f183")
VARIABLES seg, sym, got, done

vars == << seg, sym, got, done >>

Init == (* Global variables *)
        /\ seg = 0
        /\ sym = 0
        /\ got = [s \in SEGS |-> {}]
        /\ done = [s \in SEGS |-> FALSE]

Next == LET ns == (sym + 1) % SYM_N IN
          LET nseg == IF (sym + 1) % SYM_N = 0 THEN (seg + 1) % 2 ELSE seg IN
            /\ \/ /\ TRUE
                  /\ UNCHANGED <<got, done>>
               \/ /\ IF ~done[seg]
                        THEN /\ got' = [got EXCEPT ![seg] = got[seg] \cup {sym}]
                             /\ IF Cardinality(got'[seg] \cup {sym}) >= NEED
                                   THEN /\ done' = [done EXCEPT ![seg] = TRUE]
                                   ELSE /\ TRUE
                                        /\ done' = done
                        ELSE /\ TRUE
                             /\ UNCHANGED << got, done >>
            /\ sym' = ns
            /\ seg' = nseg

Spec == Init /\ [][Next]_vars

\* END TRANSLATION 

NotEarly == \A s \in SEGS : done[s] => Cardinality(got[s]) >= NEED

SymbolIds == \A s \in SEGS : got[s] \subseteq 0..(SYM_N - 1)
=============================================================================
