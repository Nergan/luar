------------------------------ MODULE LuarMail ------------------------------
\* Mailbox put / list / ack, and the phone poll in net.rs sync_chat.
\*
\* Finite bound: 3 notes, each put at most twice. A list returns at most
\* CAP = 2 envelopes with seq greater than the saved cursor. The real
\* worker uses 20; the control flow is the same bound with a smaller cap.
\* One step is one put, one accept, one ack, or a crash that drops the rest
\* of the batch. The saved cursor moves only after the whole batch.
\*
\* A second put of a note that is still on the server is a no-op.
\* A second put after ack is a new seq (the server forgot the digest).
\* Opening it again must not count: the ranges are already erased.

EXTENDS Integers, Sequences, FiniteSets

Ids == 1..3
MaxSeq == 6
CAP == 2

MinOf(S) == CHOOSE s \in S : \A t \in S : s <= t

Batch(live, after, next) ==
  LET S == {s \in 1..MaxSeq : s <= next /\ s > after /\ live[s] /= 0}
  IN IF S = {} THEN << >>
     ELSE IF Cardinality(S) = 1 THEN << MinOf(S) >>
     ELSE << MinOf(S), MinOf(S \ {MinOf(S)}) >>

(* --algorithm Mail
variables
  next = 0,
  live = [s \in 1..MaxSeq |-> 0],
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
        if puts[id] = 0 \/ (id \in erased /\ \A s \in 1..MaxSeq : live[s] /= id)
        then
          with seq = next + 1 do
            next := seq;
            live[seq] := id;
            puts[id] := puts[id] + 1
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
      queue := Batch(live, after, next);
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
\* BEGIN TRANSLATION (chksum(pcal) = "a09af1a8" /\ chksum(tla) = "3580c720")
VARIABLES next, live, after, times, erased, puts, pc, queue, idx, last

vars == << next, live, after, times, erased, puts, pc, queue, idx, last >>

ProcSet == {"peer"} \cup {"phone"}

Init == (* Global variables *)
        /\ next = 0
        /\ live = [s \in 1..MaxSeq |-> 0]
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
                  /\ UNCHANGED <<next, live, puts>>
               \/ /\ \E id \in Ids:
                       /\ next < MaxSeq
                       /\ IF puts[id] = 0 \/ (id \in erased /\ \A s \in 1..MaxSeq : live[s] /= id)
                             THEN /\ LET seq == next + 1 IN
                                       /\ next' = seq
                                       /\ live' = [live EXCEPT ![seq] = id]
                                       /\ puts' = [puts EXCEPT ![id] = puts[id] + 1]
                             ELSE /\ \E s \in 1..MaxSeq : live[s] = id
                                  /\ TRUE
                                  /\ UNCHANGED << next, live, puts >>
            /\ pc' = [pc EXCEPT !["peer"] = "PeerLoop"]
            /\ UNCHANGED << after, times, erased, queue, idx, last >>

Peer == PeerLoop

PLoop == /\ pc["phone"] = "PLoop"
         /\ \/ /\ TRUE
               /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
               /\ UNCHANGED <<queue, idx, last>>
            \/ /\ queue' = Batch(live, after, next)
               /\ idx' = 1
               /\ last' = after
               /\ pc' = [pc EXCEPT !["phone"] = "Step"]
         /\ UNCHANGED << next, live, after, times, erased, puts >>

Step == /\ pc["phone"] = "Step"
        /\ IF idx > Len(queue)
              THEN /\ after' = last
                   /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
              ELSE /\ pc' = [pc EXCEPT !["phone"] = "Accept"]
                   /\ after' = after
        /\ UNCHANGED << next, live, times, erased, puts, queue, idx, last >>

Accept == /\ pc["phone"] = "Accept"
          /\ LET s == queue[idx] IN
               LET id == live[s] IN
                 IF id /= 0 /\ id \notin erased
                    THEN /\ times' = [times EXCEPT ![id] = times[id] + 1]
                         /\ erased' = (erased \cup {id})
                    ELSE /\ TRUE
                         /\ UNCHANGED << times, erased >>
          /\ pc' = [pc EXCEPT !["phone"] = "AfterAccept"]
          /\ UNCHANGED << next, live, after, puts, queue, idx, last >>

AfterAccept == /\ pc["phone"] = "AfterAccept"
               /\ \/ /\ pc' = [pc EXCEPT !["phone"] = "Ack"]
                  \/ /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
               /\ UNCHANGED << next, live, after, times, erased, puts, queue, 
                               idx, last >>

Ack == /\ pc["phone"] = "Ack"
       /\ LET s == queue[idx] IN
            /\ live' = [live EXCEPT ![s] = 0]
            /\ last' = (IF s > last THEN s ELSE last)
            /\ idx' = idx + 1
       /\ pc' = [pc EXCEPT !["phone"] = "AfterAck"]
       /\ UNCHANGED << next, after, times, erased, puts, queue >>

AfterAck == /\ pc["phone"] = "AfterAck"
            /\ \/ /\ pc' = [pc EXCEPT !["phone"] = "Step"]
               \/ /\ pc' = [pc EXCEPT !["phone"] = "PLoop"]
            /\ UNCHANGED << next, live, after, times, erased, puts, queue, idx, 
                            last >>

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
