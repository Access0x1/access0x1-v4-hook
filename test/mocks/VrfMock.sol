// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/libraries/VRFV2PlusClient.sol";

/// A VRF v2.5 coordinator as far as a consumer meets it: `requestRandomWords` takes Chainlink's request struct and
/// returns an id; `answer` calls the consumer's `rawFulfillRandomWords` with the gas the request named, and (like the
/// real coordinator) a consumer that reverts does not make the answer revert.
contract VrfMock {
    uint256 public requests;
    uint256 private _next = 1;
    mapping(uint256 => address) public consumerOf;
    mapping(uint256 => VRFV2PlusClient.RandomWordsRequest) private _req;

    function requestRandomWords(VRFV2PlusClient.RandomWordsRequest calldata req) external returns (uint256 id) {
        id = _next++;
        consumerOf[id] = msg.sender;
        _req[id] = req;
        ++requests;
    }

    function requestOf(uint256 id) external view returns (VRFV2PlusClient.RandomWordsRequest memory) {
        return _req[id];
    }

    /// @return ok whether the consumer took the answer within the request's gas
    function answer(uint256 id, uint256 word) external returns (bool ok) {
        uint256[] memory words = new uint256[](_req[id].numWords);
        if (words.length != 0) words[0] = word;
        (ok,) = consumerOf[id].call{gas: _req[id].callbackGasLimit}(
            abi.encodeWithSignature("rawFulfillRandomWords(uint256,uint256[])", id, words)
        );
    }
}
