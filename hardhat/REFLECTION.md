# Reflection

**Q: What should be public, what should stay hidden, and what should be decided
by AI versus a human in a bounty system?**

The rules of the game should be fully public: the bounty's rubric, the reward,
the deadlines, the commitment hashes, and ultimately the revealed answers and
the final outcome — anyone should be able to audit that the bounty was run
fairly. What must stay hidden is each participant's answer *during the
submission window*, because visible answers can be copied and resubmitted as
"improvements," which is the exact flaw this redesign fixes; a commit-reveal
scheme keeps only a salted hash on-chain until the window closes, so secrecy is
temporary and verifiable rather than permanent and trust-based. The salt itself
should stay private until reveal, since it is what makes a short answer
impossible to brute-force from its commitment. AI is best at the labor-intensive,
consistent part — reading every revealed answer and scoring it against the
rubric — and on Ritual that inference runs in a TEE-backed precompile whose
result is written on-chain, so the evaluation is reproducible instead of a
black-box oracle. A human, however, should retain the final decision
(`finalizeWinner`): they are accountable for the edge cases, ambiguous rubrics,
and adversarial or off-topic submissions where a model can be wrong or gamed.
In short, make the process and results transparent, hide answers only as long as
secrecy protects fairness, let AI do the scalable judging, and keep a human
answerable for the call that moves the money.
