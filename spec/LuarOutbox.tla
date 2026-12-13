------------------------------ MODULE LuarOutbox ------------------------------
\* Local outbox, a one-week relay, and a resend when the other phone is here.
\*
\* Finite bound: one note and at most two uploads. One step is a first put,
\* a resend, a relay drop, an ack, taking or losing the receipt, or a
\* presence flip. A receipt is taken before another upload of the same note.
\* This is not the 64-digest cap and not the pad.

EXTENDS Integers

(* --algorithm Outbox
variables
  phase = "local",
  server = "empty",
  opened = 0,
  receipt = FALSE,
  present = FALSE,
  puts = 0

define
  NoDoubleOpen == opened <= 1
  DeliveredMeansOpened == (phase = "done") => (opened = 1)
  HeldOnlyWhenGone == (phase = "held") => (server = "empty" /\ ~receipt)
end define

begin
Loop:
  while TRUE do
    either
      await phase = "local" /\ puts < 2;
      server := "live";
      phase := "relay";
      puts := puts + 1;
    or
      await phase = "held" /\ present /\ ~receipt /\ puts < 2;
      server := "live";
      phase := "relay";
      puts := puts + 1;
    or
      await server = "live" /\ phase = "relay";
      server := "empty";
    or
      await server = "live";
      if opened = 0 then
        opened := 1;
      end if;
      server := "empty";
      receipt := TRUE;
    or
      await phase = "relay" /\ server = "empty" /\ ~receipt;
      phase := "held";
    or
      await receipt /\ phase /= "done";
      phase := "done";
    or
      await receipt /\ phase /= "done";
      receipt := FALSE;
    or
      present := ~present;
    end either;
  end while;
end algorithm *)
\* BEGIN TRANSLATION
VARIABLES phase, server, opened, receipt, present, puts

(* define statement *)
NoDoubleOpen == opened <= 1
DeliveredMeansOpened == (phase = "done") => (opened = 1)
HeldOnlyWhenGone == (phase = "held") => (server = "empty" /\ ~receipt)


vars == << phase, server, opened, receipt, present, puts >>

Init == (* Global variables *)
        /\ phase = "local"
        /\ server = "empty"
        /\ opened = 0
        /\ receipt = FALSE
        /\ present = FALSE
        /\ puts = 0

Next == \/ /\ phase = "local" /\ puts < 2
           /\ server' = "live"
           /\ phase' = "relay"
           /\ puts' = puts + 1
           /\ UNCHANGED <<opened, receipt, present>>
        \/ /\ phase = "held" /\ present /\ ~receipt /\ puts < 2
           /\ server' = "live"
           /\ phase' = "relay"
           /\ puts' = puts + 1
           /\ UNCHANGED <<opened, receipt, present>>
        \/ /\ server = "live" /\ phase = "relay"
           /\ server' = "empty"
           /\ UNCHANGED <<phase, opened, receipt, present, puts>>
        \/ /\ server = "live"
           /\ IF opened = 0
                 THEN /\ opened' = 1
                 ELSE /\ TRUE
                      /\ UNCHANGED opened
           /\ server' = "empty"
           /\ receipt' = TRUE
           /\ UNCHANGED <<phase, present, puts>>
        \/ /\ phase = "relay" /\ server = "empty" /\ ~receipt
           /\ phase' = "held"
           /\ UNCHANGED <<server, opened, receipt, present, puts>>
        \/ /\ receipt /\ phase /= "done"
           /\ phase' = "done"
           /\ UNCHANGED <<server, opened, receipt, present, puts>>
        \/ /\ receipt /\ phase /= "done"
           /\ receipt' = FALSE
           /\ UNCHANGED <<phase, server, opened, present, puts>>
        \/ /\ present' = ~present
           /\ UNCHANGED <<phase, server, opened, receipt, puts>>

Spec == Init /\ [][Next]_vars

\* END TRANSLATION
=============================================================================
