------------------------------ MODULE LuarMail ------------------------------
\* Mailbox put / list / ack, and the phone poll in net.rs sync_releasing.
\*
\* Finite bound: 3 notes, each put at most twice. A list returns at most
\* CAP = 2 ready envelopes. The real worker uses 20. A put first reserves a
\* seq and only then marks it ready, the same split as writing chunks and
\* then the envelope row. A crash between those writes leaves the seq live
\* and unready. The list stops there and does not return a later seq.
\*
\* A second put of a note that is still on the server finishes a missing
\* publish, or is a no-op when the seq is already ready.
\* A second put after ack is a new seq (the server forgot the digest).
\* Opening it again must not count: the ranges are already erased.
\* The saved cursor moves only after the whole listed batch.

EXTENDS Integers, Sequences, FiniteSets

Ids == 1..3
MaxSeq == 6
CAP == 2

MinOf(S) == CHOOSE s \in S : \A t \in S : s <= t

\* Ready live seqs after the cursor, stopping at the first unready live seq.
Batch(live, ready, after, next) ==
  LET liveAfter == {s \in 1..MaxSeq : s <= next /\ s > after /\ live[s] /= 0}
      hole == {s \in liveAfter : s \notin ready}
      stop == IF hole = {} THEN MaxSeq + 1 ELSE MinOf(hole)
      visible == {s \in liveAfter : s \in ready /\ s < stop}
  IN IF visible = {} THEN << >>
     ELSE IF Cardinality(visible) = 1 THEN << MinOf(visible) >>
     ELSE << MinOf(visible), MinOf(visible \ {MinOf(visible)}) >>

(* --algorithm Mail
variables
  next = 0,
  live = [s \in 1..MaxSeq |-> 0],
  ready = {},
  after = 0,
  times = [i \in Ids |-> 0],
  erased = {},
  puts = [i \in Ids |-> 0]

process Peer = "peer"
begin
PeerLoop:
  while TRUE do
    either
      skip
    or
      with id \in Ids do
        await next < MaxSeq;
        if \E s \in 1..MaxSeq : live[s] = id /\ s \notin ready
        then
          with s = CHOOSE s \in 1..MaxSeq : live[s] = id /\ s \notin ready do
            ready := ready \cup {s}
          end with
        elsif puts[id] = 0 \/ (id \in erased /\ \A s \in 1..MaxSeq : live[s] /= id)
        then
          with seq = next + 1 do
            next := seq;
            live[seq] := id;
            puts[id] := puts[id] + 1;
            either
              ready := ready \cup {seq}
            or
              skip
            end either
          end with
        else
          await \E s \in 1..MaxSeq : live[s] = id;
          skip
        end if
      end with
    end either
  end while
end process

process Phone = "phone"
variables queue = <<>>, idx = 1, last = 0
begin
PLoop:
  while TRUE do
    either
      skip
    or
      queue := Batch(live, ready, after, next);
      idx := 1;
      last := after;
      goto Step
    end either
  end while;
Step:
  if idx > Len(queue) then
    after := last;
    goto PLoop
  else
    goto Accept
  end if;
Accept:
  with s = queue[idx] do
    with id = live[s] do
      if id /= 0 /\ id \notin erased then
        times[id] := times[id] + 1;
        erased := erased \cup {id}
      else
        skip
      end if
    end with
  end with;
  goto AfterAccept;
AfterAccept:
  either
    goto Ack
  or
    goto PLoop
  end either;
Ack:
  with s = queue[idx] do
    live[s] := 0;
    ready := ready \ {s};
    last := IF s > last THEN s ELSE last;
    idx := idx + 1
  end with;
  goto AfterAck;
AfterAck:
  either
    goto Step
  or
    goto PLoop
  end either
end process
end algorithm *)
\* BEGIN TRANSLATION
VARIABLES next, live, ready, after, times, erased, puts, pc, queue, idx, last

vars == << next, live, ready, after, times, erased, puts, pc, queue, idx, 
           last >>

ProcSet == {"peer"} \cup {"phone"}

Init == (* Global variables *)
        /\ next = 0
        /\ live = [s \in 1..MaxSeq |-> 0]
        /\ ready = {}
        /\ after = 0
        /\ times = [i \in Ids |-> 0]
        /\ erased = {}
        /\ puts = [i \in Ids |-> 0]
        (* Process Phone *)
        /\ queue = <<>>
        /\ idx = 1
        /\ last = 0
        /\ pc = [self \in ProcSet |-> CASE self = "peer" -> "PeerLoop"
                                        [] self = "phone" -> "PLoop"]

PeerLoop == /\ pc["peer"] = "PeerLoop"
            /\ \/ /\ TRUE
                  /\ UNCHANGED <<next, live, ready, puts>>
               \/ /\ \E id \in Ids:
                       /\ next < MaxSeq
                       /\ IF \E s \in 1..MaxSeq : live[s] = id /\ s \notin ready
                             THEN /\ LET s == CHOOSE s \in 1..MaxSeq : live[s] = id /\ s \notin ready IN
                                       ready' = (ready \cup {s})
                                  /\ UNCHANGED << next, live, puts >>
                             ELSE /\ IF puts[id] = 0 \/ (id \in erased /\ \A s \in 1..MaxSeq : live[s] /= id)
                                        THEN /\ LET seq == next + 1 IN
                                                  /\ next' = seq
                                                  /\ live' = [live EXCEPT ![seq] = id]
                                                  /\ puts' = [puts EXCEPT ![id] = puts[id] + 1]
                                                  /\ \/ /\ ready' = (ready \cup {seq})
                                                     \/ /\ TRUE
                                                        /\ ready' = ready
                                        ELSE /\ \E s \in 1..MaxSeq : live[s] = id
                                             /\ TRUE
                                             /\ UNCHANGED << next, live, ready, 
                                                             puts >>
            /\ pc' = [pc EXCEPT !["peer"] = "PeerLoop"]
            /\ UNCHANGED << after, times, erased, queue, idx, last >>

Peer == PeerLoop

PLoop == /\ pc["phone"] = "PLoop"
         /\ \/ /\ TRUE
               /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
               /\ UNCHANGED <<queue, idx, last>>
            \/ /\ queue' = Batch(live, ready, after, next)
               /\ idx' = 1
               /\ last' = after
               /\ pc' = [pc EXCEPT !["phone"] = "Step"]
         /\ UNCHANGED << next, live, ready, after, times, erased, puts >>

Step == /\ pc["phone"] = "Step"
        /\ IF idx > Len(queue)
              THEN /\ after' = last
                   /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
              ELSE /\ pc' = [pc EXCEPT !["phone"] = "Accept"]
                   /\ after' = after
        /\ UNCHANGED << next, live, ready, times, erased, puts, queue, idx, 
                        last >>

Accept == /\ pc["phone"] = "Accept"
          /\ LET s == queue[idx] IN
               LET id == live[s] IN
                 IF id /= 0 /\ id \notin erased
                    THEN /\ times' = [times EXCEPT ![id] = times[id] + 1]
                         /\ erased' = (erased \cup {id})
                    ELSE /\ TRUE
                         /\ UNCHANGED << times, erased >>
          /\ pc' = [pc EXCEPT !["phone"] = "AfterAccept"]
          /\ UNCHANGED << next, live, ready, after, puts, queue, idx, last >>

AfterAccept == /\ pc["phone"] = "AfterAccept"
               /\ \/ /\ pc' = [pc EXCEPT !["phone"] = "Ack"]
                  \/ /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
               /\ UNCHANGED << next, live, ready, after, times, erased, puts, 
                               queue, idx, last >>

Ack == /\ pc["phone"] = "Ack"
       /\ LET s == queue[idx] IN
            /\ live' = [live EXCEPT ![s] = 0]
            /\ ready' = ready \ {s}
            /\ last' = (IF s > last THEN s ELSE last)
            /\ idx' = idx + 1
       /\ pc' = [pc EXCEPT !["phone"] = "AfterAck"]
       /\ UNCHANGED << next, after, times, erased, puts, queue >>

AfterAck == /\ pc["phone"] = "AfterAck"
            /\ \/ /\ pc' = [pc EXCEPT !["phone"] = "Step"]
               \/ /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
            /\ UNCHANGED << next, live, ready, after, times, erased, puts, 
                            queue, idx, last >>

Phone == PLoop \/ Step \/ Accept \/ AfterAccept \/ Ack \/ AfterAck

Next == Peer \/ Phone

Spec == Init /\ [][Next]_vars

\* END TRANSLATION

NoSkip == \A s \in 1..MaxSeq : live[s] /= 0 => s > after

NoDoubleOpen == \A i \in Ids : times[i] <= 1

ErasedOnce == \A i \in erased : times[i] = 1

OneRow == \A s1, s2 \in 1..MaxSeq :
  (live[s1] /= 0 /\ live[s2] /= 0 /\ live[s1] = live[s2]) => s1 = s2

BatchBound == Len(queue) <= CAP
=============================================================================
