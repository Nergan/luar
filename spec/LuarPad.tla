------------------------------ MODULE LuarPad ------------------------------
\* One phone spending its own blocks, and a crash between the two saves.
\*
\* Finite bound: 4 blocks of 2 bytes. Role 0 owns blocks 0 and 2.
\* One step is one note, one crash recovery, or one punch of the pad file.
\* Block 2 is the text reserve (the last block of this role).
\*
\* This follows chat.rs send and Chat::open:
\*   dirty is saved before the cursor moves;
\*   the cursor and the outbox are saved with dirty cleared;
\*   punch_zeros runs only after that save.
\* Recovery burns the tail of the first open block of this role, not the
\* whole plan. A plan that spilled into the next block is not on disk yet.

EXTENDS Integers, FiniteSets

BS == 2
Blocks == 0..3
Reserve == 2

Min(a, b) == IF a < b THEN a ELSE b

Span(r) == {r.block * BS + r.start + i : i \in 0..(r.len - 1)}

BytesOf(ranges) == UNION {Span(r) : r \in ranges}

Alloc(cursor, cost, allow) ==
  LET room0 == BS - cursor[0]
      take0 == IF room0 > 0 THEN Min(room0, cost) ELSE 0
      left == cost - take0
      room2 == BS - cursor[2]
      take2 == IF left > 0 /\ allow /\ room2 > 0 THEN Min(room2, left) ELSE 0
      ranges ==
        (IF take0 > 0 THEN {[block |-> 0, start |-> cursor[0], len |-> take0]} ELSE {})
        \cup
        (IF take2 > 0 THEN {[block |-> 2, start |-> cursor[2], len |-> take2]} ELSE {})
  IN IF take0 + take2 = cost THEN ranges ELSE {}

Advance(cursor, ranges) ==
  [b \in Blocks |->
     IF \E r \in ranges : r.block = b
     THEN cursor[b] + (CHOOSE r \in ranges : r.block = b).len
     ELSE cursor[b]]

\* First own block that still has bytes, in index order. Not CHOOSE.
BurnRanges(cursor) ==
  IF cursor[0] < BS
  THEN {[block |-> 0, start |-> cursor[0], len |-> BS - cursor[0]]}
  ELSE IF cursor[2] < BS
       THEN {[block |-> 2, start |-> cursor[2], len |-> BS - cursor[2]]}
       ELSE {}

(* --algorithm Pad
variables
  disk = [b \in Blocks |-> 0],
  plan = {},
  image = FALSE,
  spent = {},
  burned = {},
  wiped = {}

begin
Loop:
  while TRUE do
    either
      skip;
      goto Loop
    or
      with cost \in 1..BS, allow \in BOOLEAN do
        await Alloc(disk, cost, allow) # {};
        plan := Alloc(disk, cost, allow);
        image := ~allow
      end with;
      goto Seal
    end either
  end while;
Seal:
  either
    disk := Advance(disk, plan);
    spent := spent \cup BytesOf(plan);
    goto Wipe
  or
    with ranges = BurnRanges(disk) do
      burned := burned \cup BytesOf(ranges);
      disk := Advance(disk, ranges);
      plan := ranges;
      image := FALSE
    end with;
    goto Wipe
  end either;
Wipe:
  either
    wiped := wiped \cup BytesOf(plan);
    plan := {};
    goto Loop
  or
    plan := {};
    goto Heal
  end either;
Heal:
  \* The next open punches every byte the saved cursor already spent or burned.
  wiped := (spent \cup burned) \cup wiped;
  goto Loop
end algorithm *)
\* BEGIN TRANSLATION (chksum(pcal) = "24a9207e" /\ chksum(tla) = "2e532770")
VARIABLES disk, plan, image, spent, burned, wiped, pc

vars == << disk, plan, image, spent, burned, wiped, pc >>

Init == (* Global variables *)
        /\ disk = [b \in Blocks |-> 0]
        /\ plan = {}
        /\ image = FALSE
        /\ spent = {}
        /\ burned = {}
        /\ wiped = {}
        /\ pc = "Loop"

Loop == /\ pc = "Loop"
        /\ \/ /\ TRUE
              /\ pc' = "Loop"
              /\ UNCHANGED <<plan, image>>
           \/ /\ \E cost \in 1..BS:
                   \E allow \in BOOLEAN:
                     /\ Alloc(disk, cost, allow) # {}
                     /\ plan' = Alloc(disk, cost, allow)
                     /\ image' = ~allow
              /\ pc' = "Seal"
        /\ UNCHANGED << disk, spent, burned, wiped >>

Seal == /\ pc = "Seal"
        /\ \/ /\ disk' = Advance(disk, plan)
              /\ spent' = (spent \cup BytesOf(plan))
              /\ pc' = "Wipe"
              /\ UNCHANGED <<plan, image, burned>>
           \/ /\ LET ranges == BurnRanges(disk) IN
                   /\ burned' = (burned \cup BytesOf(ranges))
                   /\ disk' = Advance(disk, ranges)
                   /\ plan' = ranges
                   /\ image' = FALSE
              /\ pc' = "Wipe"
              /\ spent' = spent
        /\ wiped' = wiped

Wipe == /\ pc = "Wipe"
        /\ \/ /\ wiped' = (wiped \cup BytesOf(plan))
              /\ plan' = {}
              /\ pc' = "Loop"
           \/ /\ plan' = {}
              /\ pc' = "Heal"
              /\ wiped' = wiped
        /\ UNCHANGED << disk, image, spent, burned >>

Heal == /\ pc = "Heal"
        /\ wiped' = ((spent \cup burned) \cup wiped)
        /\ pc' = "Loop"
        /\ UNCHANGED << disk, plan, image, spent, burned >>

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == pc = "Done" /\ UNCHANGED vars

Next == Loop \/ Seal \/ Wipe \/ Heal
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(pc = "Done")

\* END TRANSLATION 

Below(cursor, b) == {o \in 0..(BS - 1) : o < cursor[b]}

\* A byte below the saved cursor was spent or burned, never both, and the
\* other role's blocks stay at zero. At Seal the plan is not on disk yet,
\* so it must not overlap bytes already taken.
NoDoubleSpend ==
  /\ spent \cap burned = {}
  /\ \A b \in Blocks : disk[b] \in 0..BS
  /\ \A b \in Blocks : (b % 2 = 1) => disk[b] = 0
  /\ \A b \in Blocks : \A o \in Below(disk, b) : (b * BS + o) \in (spent \cup burned)
  /\ \A i \in spent \cup burned :
       /\ i \div BS \in {0, 2}
       /\ (i % BS) < disk[i \div BS]
  /\ pc = "Seal" =>
       /\ BytesOf(plan) \cap (spent \cup burned) = {}
       /\ \A i \in BytesOf(plan) : (i % BS) >= disk[i \div BS]

ImageOk == image => \A r \in plan : r.block # Reserve

PlanAccounted == pc = "Wipe" => BytesOf(plan) \subseteq (spent \cup burned)

\* Fails: punch_zeros is a later step, and a crash there is not retried.
DurableWipe == pc = "Loop" => (spent \cup burned) \subseteq wiped
=============================================================================
