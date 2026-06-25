// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AIJudge} from "./AIJudge.sol";

/// @title AIJudge commit-reveal unit tests
/// @notice Focuses on the reveal lifecycle: a commitment hides the answer until
///         the commit window closes, and a reveal is only accepted when it
///         hashes back to the stored commitment within the reveal window.
contract AIJudgeTest is Test {
    AIJudge internal judge;

    address internal bountyOwner = address(0xA11CE);
    address internal alice = address(0xA1);
    address internal bob = address(0xB0B);

    uint256 internal constant START = 1_000_000;
    uint256 internal commitDeadline;
    uint256 internal revealDeadline;
    uint256 internal bountyId;

    string internal constant ANSWER = "ZK rollups settle proofs on L1";
    bytes32 internal constant SALT = keccak256("alice-secret-salt");

    function setUp() public {
        judge = new AIJudge();

        vm.warp(START);
        commitDeadline = START + 1 days;
        revealDeadline = commitDeadline + 1 days;

        vm.deal(bountyOwner, 10 ether);
        vm.prank(bountyOwner);
        bountyId = judge.createBounty{value: 1 ether}(
            "Best L2 explainer",
            "Reward the clearest, most accurate answer.",
            commitDeadline,
            revealDeadline
        );
    }

    // --- helpers ---------------------------------------------------------

    function _commitmentFor(
        string memory answer,
        bytes32 salt,
        address who
    ) internal view returns (bytes32) {
        return judge.computeCommitment(answer, salt, who, bountyId);
    }

    function _commitAs(address who, bytes32 commitment) internal {
        vm.prank(who);
        judge.submitCommitment(bountyId, commitment);
    }

    // --- commit phase ----------------------------------------------------

    function test_Commit_HidesAnswerUntilReveal() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        (
            address submitter,
            bytes32 commitment,
            string memory answer,
            bool revealed
        ) = judge.getSubmission(bountyId, 0);

        assertEq(submitter, alice);
        assertEq(commitment, _commitmentFor(ANSWER, SALT, alice));
        assertEq(bytes(answer).length, 0, "answer must not be on-chain yet");
        assertFalse(revealed, "must not be revealed before reveal phase");
    }

    function test_Commit_AfterDeadline_Reverts() public {
        bytes32 commitment = _commitmentFor(ANSWER, SALT, alice);
        vm.warp(commitDeadline);
        vm.expectRevert(bytes("commit window closed"));
        _commitAs(alice, commitment);
    }

    function test_Commit_Twice_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));
        bytes32 second = _commitmentFor("different", SALT, alice);
        vm.expectRevert(bytes("already committed"));
        _commitAs(alice, second);
    }

    // --- reveal phase: happy path ---------------------------------------

    function test_Reveal_Succeeds_WithCorrectAnswerAndSalt() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(commitDeadline); // reveal window opens at the commit deadline
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);

        (, , string memory answer, bool revealed) = judge.getSubmission(
            bountyId,
            0
        );
        assertEq(answer, ANSWER);
        assertTrue(revealed);
    }

    // --- reveal phase: failure cases ------------------------------------

    function test_Reveal_WrongSalt_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(commitDeadline);
        vm.expectRevert(bytes("commitment mismatch"));
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, keccak256("wrong-salt"));
    }

    function test_Reveal_WrongAnswer_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(commitDeadline);
        vm.expectRevert(bytes("commitment mismatch"));
        vm.prank(alice);
        judge.revealAnswer(bountyId, "a tampered answer", SALT);
    }

    function test_Reveal_BySomeoneElse_Reverts() public {
        // Bob cannot reveal Alice's answer: the commitment is bound to msg.sender,
        // and Bob never committed himself.
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(commitDeadline);
        vm.expectRevert(bytes("nothing committed"));
        vm.prank(bob);
        judge.revealAnswer(bountyId, ANSWER, SALT);
    }

    function test_Reveal_BeforeCommitDeadline_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        // still inside the commit window
        vm.expectRevert(bytes("reveal not started"));
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
    }

    function test_Reveal_AfterRevealDeadline_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(revealDeadline + 1);
        vm.expectRevert(bytes("reveal window closed"));
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
    }

    function test_Reveal_Twice_Reverts() public {
        _commitAs(alice, _commitmentFor(ANSWER, SALT, alice));

        vm.warp(commitDeadline);
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);

        vm.expectRevert(bytes("already revealed"));
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
    }

    // --- binding & encoding ---------------------------------------------

    function test_Commitment_IsBoundToSubmitter() public view {
        // Same answer + salt produces different commitments for different senders,
        // so a commitment cannot be replayed under another address.
        bytes32 forAlice = _commitmentFor(ANSWER, SALT, alice);
        bytes32 forBob = _commitmentFor(ANSWER, SALT, bob);
        assertTrue(forAlice != forBob);
    }

    function test_ComputeCommitment_MatchesAbiEncode() public view {
        bytes32 expected = keccak256(
            abi.encode(ANSWER, SALT, alice, bountyId)
        );
        assertEq(_commitmentFor(ANSWER, SALT, alice), expected);
    }

    // --- fuzz: any commit round-trips through reveal ---------------------

    function testFuzz_CommitRevealRoundTrip(
        string calldata answer,
        bytes32 salt
    ) public {
        vm.assume(bytes(answer).length <= judge.MAX_ANSWER_LENGTH());

        bytes32 commitment = judge.computeCommitment(
            answer,
            salt,
            alice,
            bountyId
        );
        _commitAs(alice, commitment);

        vm.warp(commitDeadline);
        vm.prank(alice);
        judge.revealAnswer(bountyId, answer, salt);

        (, , string memory stored, bool revealed) = judge.getSubmission(
            bountyId,
            0
        );
        assertEq(stored, answer);
        assertTrue(revealed);
    }
}
