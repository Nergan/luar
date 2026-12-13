------------------------------ MODULE LuarSeen ------------------------------
\* Not the app. chat.rs keeps a seen list of the last 64 digests AND rejects
\* a wire whose ranges were already erased. This algorithm has only the cap.
\* TLC should find a second open of note 1 after the cap drops it.
\*
\* Finite bound: 3 notes, cap 2.

EXTENDS Integers, Sequences, TLC

In(seq, x) == \E i \in 1..Len(seq) : seq[i] = x

(* --algorithm SeenCap
variables
  seen = <<>>,
  times = [i \in 1..3 |-> 0],
  n = 1

begin
Deliver:
  while n <= 3 do
    if ~In(seen, n) then
      times[n] := times[n] + 1
    else
      skip
    end if;
    seen := IF Len(Append(seen, n)) > 2 THEN Tail(Append(seen, n)) ELSE Append(seen, n);
    n := n + 1
  end while;
Replay:
  if ~In(seen, 1) then
    times[1] := times[1] + 1
  else
    skip
  end if;
  assert times[1] <= 1
end algorithm *)
\* BEGIN TRANSLATION (chksum(pcal) = "99d1a9c0" /\ chksum(tla) = "3a67590b")
VARIABLES seen, times, n, pc

vars == << seen, times, n, pc >>

Init == (* Global variables *)
        /\ seen = <<>>
        /\ times = [i \in 1..3 |-> 0]
        /\ n = 1
        /\ pc = "Deliver"

Deliver == /\ pc = "Deliver"
           /\ IF n <= 3
                 THEN /\ IF ~In(seen, n)
                            THEN /\ times' = [times EXCEPT ![n] = times[n] + 1]
                            ELSE /\ TRUE
                                 /\ times' = times
                      /\ seen' = (IF Len(Append(seen, n)) > 2 THEN Tail(Append(seen, n)) ELSE Append(seen, n))
                      /\ n' = n + 1
                      /\ pc' = "Deliver"
                 ELSE /\ pc' = "Replay"
                      /\ UNCHANGED << seen, times, n >>

Replay == /\ pc = "Replay"
          /\ IF ~In(seen, 1)
                THEN /\ times' = [times EXCEPT ![1] = times[1] + 1]
                ELSE /\ TRUE
                     /\ times' = times
          /\ Assert(times'[1] <= 1, 
                    "Failure of assertion at line 35, column 3.")
          /\ pc' = "Done"
          /\ UNCHANGED << seen, n >>

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == pc = "Done" /\ UNCHANGED vars

Next == Deliver \/ Replay
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(pc = "Done")

\* END TRANSLATION 
=============================================================================
