// SPDX-License-Identifier: MIT

pragma solidity ^0.8.27;

import { EIP8141SignatureVerifier } from "../mixins/EIP8141SignatureVerifier.sol";

contract EIP8141SignatureVerifierTest is EIP8141SignatureVerifier {
    function verify(address maker, bytes32 digest, bytes calldata signature) external view returns (bool) {
        return _verifySignature(maker, digest, signature);
    }
}

// Local EVMs do not implement HASCLAIM. Match the exact input at the wrapper boundary.
contract ClaimInputMock {
    bytes32 private immutable _EXPECTED;

    constructor(bytes memory expected) {
        _EXPECTED = keccak256(expected);
    }

    fallback(bytes calldata input) external returns (bytes memory) {
        return abi.encode(keccak256(input) == _EXPECTED);
    }
}
