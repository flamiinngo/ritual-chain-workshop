# Privacy-Preserving AI Bounty Judge — Commit-Reveal

A redesign of the workshop `AIJudge` contract that closes the **answer-copying
flaw**: in the original, `submitAnswer` stored every answer in plaintext, so
anyone could read a strong answer, copy it, and submit an "improved" version
before judging. This version uses a **commit-reveal** scheme so submissions stay
hidden until the submission window closes.

> Track: **Required — Commit-Reveal Bounty.** Built on the Ritual chain workshop
> starter (`contracts/AIJudge.sol`), keeping the AI judging step that calls the
> Ritual `LLM_INFERENCE` precompile.

## The flaw we fix

The original lifecycle let answers be read the moment they were submitted:

```
submitAnswer(bountyId, "my full answer")   // <-- plaintext, copyable by anyone
```

Commit-reveal removes the plaintext from the open submission phase entirely.

## Lifecycle

A bounty moves through four phases, gated by two deadlines set at creation
(`commitDeadline` and `revealDeadline`):

| Phase | Who | Function | What happens |
| --- | --- | --- | --- |
| 1. Create | Bounty owner | `createBounty(title, rubric, commitDeadline, revealDeadline)` (payable) | Funds the reward, sets the two windows. |
| 2. Commit | Participants | `submitCommitment(bountyId, commitment)` | Stores only a **hash**. No answer is on-chain, so nothing can be copied. One commitment per address. |
| 3. Reveal | Participants | `revealAnswer(bountyId, answer, salt)` | Opens at `commitDeadline`. The plaintext is published only if it hashes back to the stored commitment. |
| 4. Judge | Bounty owner | `judgeAll(bountyId, llmInput)` | After `revealDeadline`. Sends the revealed answers + rubric to the Ritual LLM precompile and stores the AI review. |
| 5. Finalize | Bounty owner | `finalizeWinner(bountyId, winnerIndex)` | Pays the reward to a winner whose answer was revealed. |

### The commitment

```solidity
commitment = keccak256(abi.encode(answer, salt, msg.sender, bountyId))
```

- **`answer`** — what you'll later reveal.
- **`salt`** — a secret random `bytes32`; without it, a short answer could be
  brute-forced from its hash.
- **`msg.sender`** — binds the commitment to you, so no one can replay your hash
  under their own address.
- **`bountyId`** — binds it to this bounty, so a commitment can't be reused
  across bounties.

Use the on-chain helper `computeCommitment(answer, salt, submitter, bountyId)`
so off-chain code (frontend/scripts) hashes exactly the way the contract checks.

> **Why `abi.encode`, not `abi.encodePacked`?** With `encodePacked`, the
> dynamic `answer` and the fixed `salt` have no boundary marker, so an attacker
> could shift bytes between them to reveal a *different* `(answer, salt)` that
> still matches the commitment. `abi.encode` length-prefixes the string and
> eliminates that collision. See `ARCHITECTURE.md`.

## Build, test, deploy

This is a **Hardhat 3** project (Solidity `0.8.24`, `viem`, `forge-std`).

```bash
cd hardhat
npm install

# Compile and typecheck
npx hardhat build

# Run the commit-reveal unit tests
npx hardhat test solidity
```

### Deploy to the Ritual chain

The Ritual network is preconfigured in `hardhat.config.ts`
(RPC `https://rpc.ritualfoundation.org`, chain id `1979`).

```bash
# Provide the deployer key (kept in the encrypted Hardhat keystore, not in git)
npx hardhat keystore set DEPLOYER_PRIVATE_KEY

# Deploy
npx hardhat ignition deploy --network ritual ignition/modules/AIJudge.ts
```

Ignition prints the **deployed contract address** and the **deploy transaction
hash** — the two values the Proof-of-Building form asks for.

## Tests (`contracts/AIJudge.t.sol`)

Reveal-focused unit tests, including:

- answer stays hidden after commit (empty on-chain, `revealed == false`);
- successful reveal with the correct answer + salt;
- reveal rejected on **wrong salt**, **wrong answer**, **wrong sender**;
- phase guards: no commit after `commitDeadline`, no reveal before it or after
  `revealDeadline`;
- no double-commit, no double-reveal;
- commitment is bound to the submitter;
- a fuzz test asserting any `(answer, salt)` round-trips through commit→reveal.

## Files

- `contracts/AIJudge.sol` — the commit-reveal bounty judge.
- `contracts/AIJudge.t.sol` — reveal-case unit tests.
- `contracts/utils/PrecompileConsumer.sol` — Ritual precompile addresses/helpers (unchanged).
- `ignition/modules/AIJudge.ts` — deployment module.
- `ARCHITECTURE.md` — design rationale, trust model, threat notes.
- `REFLECTION.md` — answer to the assignment's reflection question.
