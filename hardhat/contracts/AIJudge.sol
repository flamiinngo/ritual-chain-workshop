// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PrecompileConsumer} from "./utils/PrecompileConsumer.sol";

interface IRitualWallet {
    function deposit(uint256 lockDuration) external payable;

    function depositFor(address user, uint256 lockDuration) external payable;

    function withdraw(uint256 amount) external;

    function balanceOf(address) external view returns (uint256);

    function lockUntil(address) external view returns (uint256);
}

/// @title AIJudge — Privacy-Preserving AI Bounty Judge (Commit-Reveal track)
/// @notice Participants commit to a hash of their answer during the submission
///         window so that no one can read or copy an answer before the window
///         closes. After the commit deadline they reveal the plaintext answer
///         plus their salt; the contract verifies the reveal against the stored
///         commitment. Only correctly revealed answers are eligible for AI
///         judging and for winning the reward.
/// @dev    The commitment binds the answer to the submitter and the bounty:
///         commitment == keccak256(abi.encode(answer, salt, msg.sender, bountyId)).
///         `abi.encode` (not `encodePacked`) is used so the boundary between the
///         dynamic `answer` and the fixed-size `salt` is unambiguous and cannot
///         be shifted to forge a colliding (answer, salt) pair.
contract AIJudge is PrecompileConsumer {
    uint256 public constant MAX_SUBMISSIONS = 10;
    uint256 public constant MAX_ANSWER_LENGTH = 2_000;

    uint256 public nextBountyId = 1;

    IRitualWallet wallet =
        IRitualWallet(0x532F0dF0896F353d8C3DD8cc134e8129DA2a3948);

    struct Submission {
        address submitter;
        bytes32 commitment; // hash committed during the submission window
        string answer; // empty until revealed
        bool revealed; // true once a valid reveal is recorded
    }

    struct Bounty {
        address owner;
        string title;
        string rubric;
        uint256 reward;
        uint256 commitDeadline; // commitments accepted strictly before this time
        uint256 revealDeadline; // reveals accepted up to and including this time
        bool judged;
        bool finalized;
        bytes aiReview;
        uint256 winnerIndex;
        Submission[] submissions;
    }

    struct ConvoHistory {
        string storageType;
        string path;
        string secretsName;
    }

    mapping(uint256 => Bounty) public bounties;

    // bountyId => submitter => has an open commitment for this bounty
    mapping(uint256 => mapping(address => bool)) public hasCommitted;
    // bountyId => submitter => index into Bounty.submissions
    mapping(uint256 => mapping(address => uint256)) public commitmentIndex;

    event BountyCreated(
        uint256 indexed bountyId,
        address indexed owner,
        string title,
        uint256 reward,
        uint256 commitDeadline,
        uint256 revealDeadline
    );

    event CommitmentSubmitted(
        uint256 indexed bountyId,
        uint256 indexed submissionIndex,
        address indexed submitter,
        bytes32 commitment
    );

    event AnswerRevealed(
        uint256 indexed bountyId,
        uint256 indexed submissionIndex,
        address indexed submitter
    );

    event AllAnswersJudged(uint256 indexed bountyId, bytes aiReview);

    event WinnerFinalized(
        uint256 indexed bountyId,
        uint256 indexed winnerIndex,
        address indexed winner,
        uint256 reward
    );

    modifier onlyOwner(uint256 bountyId) {
        require(msg.sender == bounties[bountyId].owner, "not bounty owner");
        _;
    }

    modifier bountyExists(uint256 bountyId) {
        require(bounties[bountyId].owner != address(0), "bounty not found");
        _;
    }

    /// @notice Create a bounty with a commit window and a reveal window.
    /// @param title            Human-readable bounty title.
    /// @param rubric           Judging rubric handed to the AI judge.
    /// @param commitDeadline   Unix time after which no new commitments are accepted.
    /// @param revealDeadline   Unix time after which no reveals are accepted; must
    ///                         be strictly after commitDeadline.
    function createBounty(
        string calldata title,
        string calldata rubric,
        uint256 commitDeadline,
        uint256 revealDeadline
    ) external payable returns (uint256 bountyId) {
        require(msg.value > 0, "reward required");
        require(commitDeadline > block.timestamp, "commit deadline in past");
        require(revealDeadline > commitDeadline, "reveal must follow commit");

        bountyId = nextBountyId++;

        Bounty storage bounty = bounties[bountyId];

        bounty.owner = msg.sender;
        bounty.title = title;
        bounty.rubric = rubric;
        bounty.reward = msg.value;
        bounty.commitDeadline = commitDeadline;
        bounty.revealDeadline = revealDeadline;
        bounty.winnerIndex = type(uint256).max;

        emit BountyCreated(
            bountyId,
            msg.sender,
            title,
            msg.value,
            commitDeadline,
            revealDeadline
        );
    }

    /// @notice Submit a commitment (hash) during the commit window. The answer
    ///         itself is never put on-chain here, so it stays private until reveal.
    /// @param bountyId   Target bounty.
    /// @param commitment keccak256(abi.encode(answer, salt, msg.sender, bountyId)).
    function submitCommitment(
        uint256 bountyId,
        bytes32 commitment
    ) external bountyExists(bountyId) {
        Bounty storage bounty = bounties[bountyId];

        require(block.timestamp < bounty.commitDeadline, "commit window closed");
        require(!bounty.judged, "already judged");
        require(!bounty.finalized, "already finalized");
        require(commitment != bytes32(0), "empty commitment");
        require(!hasCommitted[bountyId][msg.sender], "already committed");
        require(
            bounty.submissions.length < MAX_SUBMISSIONS,
            "too many submissions"
        );

        uint256 index = bounty.submissions.length;

        bounty.submissions.push(
            Submission({
                submitter: msg.sender,
                commitment: commitment,
                answer: "",
                revealed: false
            })
        );

        hasCommitted[bountyId][msg.sender] = true;
        commitmentIndex[bountyId][msg.sender] = index;

        emit CommitmentSubmitted(bountyId, index, msg.sender, commitment);
    }

    /// @notice Reveal a previously committed answer during the reveal window.
    ///         The reveal only succeeds if it hashes to the stored commitment.
    /// @param bountyId Target bounty.
    /// @param answer   The plaintext answer originally committed to.
    /// @param salt     The secret salt originally committed to.
    function revealAnswer(
        uint256 bountyId,
        string calldata answer,
        bytes32 salt
    ) external bountyExists(bountyId) {
        Bounty storage bounty = bounties[bountyId];

        require(
            block.timestamp >= bounty.commitDeadline,
            "reveal not started"
        );
        require(block.timestamp <= bounty.revealDeadline, "reveal window closed");
        require(!bounty.judged, "already judged");
        require(!bounty.finalized, "already finalized");
        require(hasCommitted[bountyId][msg.sender], "nothing committed");
        require(bytes(answer).length <= MAX_ANSWER_LENGTH, "answer too long");

        uint256 index = commitmentIndex[bountyId][msg.sender];
        Submission storage submission = bounty.submissions[index];

        require(!submission.revealed, "already revealed");
        require(
            computeCommitment(answer, salt, msg.sender, bountyId) ==
                submission.commitment,
            "commitment mismatch"
        );

        submission.answer = answer;
        submission.revealed = true;

        emit AnswerRevealed(bountyId, index, msg.sender);
    }

    /// @notice Run the AI judge over the revealed submissions after the reveal
    ///         window has closed. `llmInput` is built off-chain from the revealed
    ///         answers and the rubric and passed to the LLM inference precompile.
    function judgeAll(
        uint256 bountyId,
        bytes calldata llmInput
    ) external bountyExists(bountyId) onlyOwner(bountyId) {
        Bounty storage bounty = bounties[bountyId];

        require(
            block.timestamp > bounty.revealDeadline,
            "reveal window open"
        );
        require(!bounty.judged, "already judged");
        require(!bounty.finalized, "already finalized");
        require(_hasRevealed(bounty), "no revealed answers");

        bytes memory output = _executePrecompile(
            LLM_INFERENCE_PRECOMPILE,
            llmInput
        );

        (
            bool hasError,
            bytes memory completionData,
            ,
            string memory errorMessage,

        ) = abi.decode(output, (bool, bytes, bytes, string, ConvoHistory));

        require(!hasError, errorMessage);

        bounty.judged = true;
        bounty.aiReview = completionData;

        emit AllAnswersJudged(bountyId, completionData);
    }

    /// @notice Finalize the winner and pay out the reward. The winning
    ///         submission must have been revealed.
    function finalizeWinner(
        uint256 bountyId,
        uint256 winnerIndex
    ) external bountyExists(bountyId) onlyOwner(bountyId) {
        Bounty storage bounty = bounties[bountyId];

        require(bounty.judged, "not judged yet");
        require(!bounty.finalized, "already finalized");
        require(winnerIndex < bounty.submissions.length, "invalid index");
        require(bounty.submissions[winnerIndex].revealed, "winner not revealed");

        bounty.finalized = true;
        bounty.winnerIndex = winnerIndex;

        address winner = bounty.submissions[winnerIndex].submitter;
        uint256 reward = bounty.reward;
        bounty.reward = 0;

        (bool ok, ) = payable(winner).call{value: reward}("");
        require(ok, "payment failed");

        emit WinnerFinalized(bountyId, winnerIndex, winner, reward);
    }

    /// @notice Pure helper so off-chain code (frontend, tests) computes the
    ///         commitment exactly the way the contract verifies it.
    function computeCommitment(
        string memory answer,
        bytes32 salt,
        address submitter,
        uint256 bountyId
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(answer, salt, submitter, bountyId));
    }

    function _hasRevealed(Bounty storage bounty) internal view returns (bool) {
        uint256 length = bounty.submissions.length;
        for (uint256 i = 0; i < length; i++) {
            if (bounty.submissions[i].revealed) {
                return true;
            }
        }
        return false;
    }

    function getBounty(
        uint256 bountyId
    )
        external
        view
        bountyExists(bountyId)
        returns (
            address owner,
            string memory title,
            string memory rubric,
            uint256 reward,
            uint256 commitDeadline,
            uint256 revealDeadline,
            bool judged,
            bool finalized,
            uint256 submissionCount,
            uint256 winnerIndex,
            bytes memory aiReview
        )
    {
        Bounty storage bounty = bounties[bountyId];

        return (
            bounty.owner,
            bounty.title,
            bounty.rubric,
            bounty.reward,
            bounty.commitDeadline,
            bounty.revealDeadline,
            bounty.judged,
            bounty.finalized,
            bounty.submissions.length,
            bounty.winnerIndex,
            bounty.aiReview
        );
    }

    /// @notice Returns submission metadata. Before reveal, `answer` is empty and
    ///         `revealed` is false — the plaintext is simply not on-chain yet.
    function getSubmission(
        uint256 bountyId,
        uint256 index
    )
        external
        view
        bountyExists(bountyId)
        returns (
            address submitter,
            bytes32 commitment,
            string memory answer,
            bool revealed
        )
    {
        Bounty storage bounty = bounties[bountyId];

        require(index < bounty.submissions.length, "invalid index");

        Submission storage submission = bounty.submissions[index];

        return (
            submission.submitter,
            submission.commitment,
            submission.answer,
            submission.revealed
        );
    }
}
