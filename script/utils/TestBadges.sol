// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title TestBadges
/// @notice TEST ONLY, for the test networks (Unichain Sepolia 1301, Ethereum Sepolia 11155111, Robinhood Chain testnet 46630): a stand-in for the Access0x1 human badge (CredentialSbt) where no badge
///         contract and no World ID verifier exist. It answers the one question HumanCheck asks of a badge contract,
///         `hasValidCredential(account, credType)`, from a list its keeper writes by hand. Nobody here was checked by World ID:
///         a wallet on this list is a tester the keeper named, nothing more. It refuses to be deployed on any other chain.
/// @dev The real badge is minted once per World ID per chain after World's proof; this list proves only that the pot, the
///      human check and the pages work end to end. A real badge contract means a new human check and a new pot (the pot
///      names its human check once).
contract TestBadges {
    /// @notice What this contract is, in words, for anyone who reads it on the explorer.
    string public constant WHAT = "TEST ONLY: a hand-kept list of tester wallets, not World ID";
    /// @notice The only badge type it answers for: keccak256("access0x1.human"), the one HumanCheck counts.
    bytes32 public constant HUMAN = keccak256("access0x1.human");

    /// @notice Who writes the list: the deployer, for ever.
    address public immutable keeper;
    mapping(address account => bool) public listed;

    event Listed(address indexed account, bool on);

    error NotKeeper();
    error TestnetOnly();

    constructor(address keeper_) {
        if (block.chainid != 1301 && block.chainid != 11155111 && block.chainid != 46630 && block.chainid != 31337) {
            revert TestnetOnly();
        }
        keeper = keeper_;
    }

    /// @notice The keeper puts `account` on the list or takes it off.
    function list(address account, bool on) external {
        if (msg.sender != keeper) revert NotKeeper();
        listed[account] = on;
        emit Listed(account, on);
    }

    /// @notice HumanCheck's question: true only for a listed account and the human badge type.
    function hasValidCredential(address account, bytes32 credType) external view returns (bool) {
        return credType == HUMAN && listed[account];
    }
}
