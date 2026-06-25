# Architecture Note — Commit-Reveal AI Bounty Judge

## 1. Problem

The workshop starter stored answers in plaintext via `submitAnswer`. That made
the bounty trivially gameable: a participant could watch the mempool / read
contract state, copy the best answer, tweak it, and resubmit before judging.
The fix has to keep answers **secret during the submission phase** while still
letting an AI judge evaluate them afterwards.

## 2. Approach: two-phase commit-reveal

We split submission into a **commit** phase and a **reveal** phase, separated by
`commitDeadline`, with a final `revealDeadline`:

```
create ──► [ commit window ] ──commitDeadline──► [ reveal window ] ──revealDeadline──► judge ──► finalize
            submitCommitment                       revealAnswer                          judgeAll  finalizeWinner
            (hash only)                            (plaintext + salt, verified)
```

During the commit window the chain only ever sees
`keccak256(abi.encode(answer, salt, msg.sender, bountyId))`. The plaintext does
not exist on-chain until its author chooses to reveal it, after the window has
closed — so there is nothing to copy.

### Data model

Each `Submission` carries `{ submitter, commitment, answer, revealed }`. The
`answer` is empty and `revealed` is `false` until a valid reveal. Two mappings,
`hasCommitted` and `commitmentIndex`, enforce one commitment per address and let
a reveal find its slot in O(1).

## 3. Why these four fields are in the hash

| Field | Without it… |
| --- | --- |
| `answer` | nothing to verify against. |
| `salt` | short/low-entropy answers are brute-forceable from the hash (a dictionary attack on the commitment). |
| `msg.sender` | someone could copy your commitment hash and submit it under their own address, racing your reveal. |
| `bountyId` | the same commitment could be replayed across different bounties. |

## 4. `abi.encode` vs `abi.encodePacked` (the real footgun)

The spec writes `keccak256(answer, salt, msg.sender, bountyId)`. The naive
implementation is `abi.encodePacked(...)`. That is **unsafe here**: `encodePacked`
concatenates without length prefixes, and `answer` is a dynamic `string`. An
attacker can move the byte boundary between `answer` and `salt`, producing a
different `(answer', salt')` that packs to the same bytes and therefore the same
commitment — letting them reveal something other than what they committed.

`abi.encode` length-prefixes the dynamic `string`, so the `(answer, salt)`
decomposition is unique. We expose `computeCommitment(...)` as a `public pure`
function so the frontend and tests hash identically to the contract.

## 5. Trust model — what's on-chain vs off-chain

- **On-chain (trustless):** the windows/deadlines, the commitment binding, the
  reveal verification, escrow of the reward, and the payout. None of these rely
  on a server being honest.
- **AI judging (`judgeAll`):** runs through Ritual's `LLM_INFERENCE` precompile
  (`address(0x0802)`). The inference happens in Ritual's TEE-backed execution
  environment and the result (`aiReview`) is written on-chain, so the review is
  verifiable and tamper-evident rather than coming from an off-chain oracle.
- **Human discretion (`finalizeWinner`):** the bounty owner picks the winning
  index. The AI produces a recommendation/review; a human commits the final
  decision and triggers payment. This keeps a human accountable for edge cases
  the model gets wrong, while the AI does the heavy comparison work.

## 6. Threats considered

- **Answer copying** — eliminated; no plaintext during the commit window.
- **Commitment replay / theft** — bound to `msg.sender` and `bountyId`.
- **Hash brute force** — mitigated by the required secret `salt`.
- **Reveal griefing** — a participant who never reveals simply isn't eligible;
  `_hasRevealed` requires at least one revealed answer before judging, and
  `finalizeWinner` requires the chosen winner to have revealed.
- **Reentrancy on payout** — `finalizeWinner` zeroes `reward` and flips
  `finalized` **before** the external `call` (checks-effects-interactions).
- **Double processing** — `judged`/`finalized` flags make judging and payout
  one-shot.

## 7. Known limitations / future work

- A malicious owner can decline to judge/finalize, locking funds. A production
  version would add a timeout that refunds participants if the owner stalls.
- The LLM input (`llmInput`) is assembled off-chain by the owner; a fuller
  design would derive it on-chain from the revealed answers + rubric to remove
  owner discretion over what the model sees.
- Reward goes to a single winner; splitting across ranked winners is future work.
