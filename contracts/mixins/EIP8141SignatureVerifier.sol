// SPDX-License-Identifier: MIT

pragma solidity ^0.8.27;

import { ECDSA } from "../libraries/ECDSA.sol";

/// @notice Each deployment gets a dedicated claim registry without adding storage to the consumer.
abstract contract EIP8141SignatureVerifier {
    /// @notice Register or revoke keys at this address, not at the consumer.
    EIP8141ClaimRegistry public immutable claimVerifier = new EIP8141ClaimRegistry();

    /// @dev Use only where the original policy accepts both ECDSA and ERC-1271.
    function _verifySignature(address maker, bytes32 digest, bytes calldata signature) internal view returns (bool) {
        // Keep the consumer as the caller for ERC-1271 wallets.
        return _check(EIP8141ClaimRegistry.verifySignature.selector, maker, digest, signature)
            || ECDSA.isValidSignature(maker, digest, signature);
    }

    function _verifyClaim(address maker, bytes32 digest, bytes calldata signature) internal view returns (bool) {
        return _check(EIP8141ClaimRegistry.verifyClaim.selector, maker, digest, signature);
    }

    function _check(bytes4 selector, address maker, bytes32 digest, bytes calldata signature) private view returns (bool valid) {
        EIP8141ClaimRegistry registry = claimVerifier;
        // Both methods read the signature directly after the two static arguments.
        assembly ("memory-safe") {
            if lt(sub(signature.length, 64), 38) {
                let ptr := mload(0x40)
                mstore(ptr, selector)
                mstore(add(ptr, 4), and(maker, 0xffffffffffffffffffffffffffffffffffffffff))
                mstore(add(ptr, 36), digest)
                calldatacopy(add(ptr, 68), signature.offset, signature.length)
                if staticcall(gas(), registry, ptr, add(68, signature.length), 0, 32) {
                    valid := and(eq(returndatasize(), 32), eq(mload(0), 1))
                }
            }
        }
    }
}

/// @notice Per-contract authorization of EIP-8141 claims over an application digest.
contract EIP8141ClaimRegistry {
    // Preserve the exact application tag from the prototype, including the final double parenthesis.
    bytes4 private constant _TAG = bytes4(keccak256("EIP8141Signature(bytes32 verifier, uint8 offset, bytes pubkey))"));
    address private immutable _HAS_CLAIM = address(new HasClaimWrapper());

    mapping(bytes32 config => address maker) public authorized;

    event EIP8141ConfigSet(bytes32 indexed config, address indexed maker, bytes32 verifier, uint8 offset, bytes pubkey);
    event EIP8141ConfigRevoke(bytes32 indexed config, address indexed maker);

    error InvalidClaimConfig();
    error UnauthorizedRevoke();

    /// @notice Authorize a verifier and key for the caller. Offset is the number of zero bytes before the digest.
    function authorizeConfig(bytes32 verifier, uint8 offset, bytes calldata pubkey) external {
        if (uint256(verifier) > type(uint160).max || offset > 32 || pubkey.length < 32 || pubkey.length > 64) {
            revert InvalidClaimConfig();
        }
        if (bytes32(pubkey[:32]) == 0 && bytes32(pubkey[pubkey.length - 32:]) == 0) revert InvalidClaimConfig();
        bytes32 config = keccak256(abi.encode(msg.sender, verifier, offset, pubkey));
        authorized[config] = msg.sender;
        emit EIP8141ConfigSet(config, msg.sender, verifier, offset, pubkey);
    }

    /// @notice Revoke one configuration on this contract. Legacy signatures remain valid.
    function revokeConfig(bytes32 config) external {
        if (authorized[config] != msg.sender) revert UnauthorizedRevoke();
        delete authorized[config];
        emit EIP8141ConfigRevoke(config, msg.sender);
    }

    /// @notice Check a compact or full ECDSA signature or an EIP-8141 claim appended to calldata.
    function verifySignature(address maker, bytes32 digest) external view returns (bool) {
        bytes calldata signature = msg.data[68:];
        if (signature.length <= 65) return maker != address(0) && ECDSA.recover(digest, signature) == maker;
        return _verifyClaim(maker, digest, signature);
    }

    /// @notice Check only an EIP-8141 claim appended to calldata.
    function verifyClaim(address maker, bytes32 digest) external view returns (bool) {
        return _verifyClaim(maker, digest, msg.data[68:]);
    }

    /// @dev Packed tag (4) | verifier (32) | offset (1) | key (32..64). The proof stays in the PROOF frame.
    function _verifyClaim(address maker, bytes32 digest, bytes calldata signature) private view returns (bool) {
        if (maker == address(0) || digest == 0 || signature.length < 69 || signature.length > 101) return false;
        if (bytes4(signature[:4]) != _TAG) return false;
        bytes32 verifier = bytes32(signature[4:36]);
        uint8 offset = uint8(signature[36]);
        bytes calldata pubkey = signature[37:];
        if (authorized[keccak256(abi.encode(maker, verifier, offset, pubkey))] != maker) return false;

        bytes memory input = abi.encodePacked(
            verifier, uint8(pubkey.length), uint8(32 + offset), pubkey, new bytes(offset), digest
        );
        // Bound gas on chains where 0xb4 is undefined.
        (bool ok, bytes memory result) = _HAS_CLAIM.staticcall{gas: 10000}(input);
        return ok && result.length == 32 && abi.decode(result, (uint256)) == 1;
    }
}

/// @dev Isolate HASCLAIM until Solidity supports it. Input is verifier || claim.
contract HasClaimWrapper {
    constructor() {
        bytes memory runtime =
            hex"365f5f37"   // calldatacopy(0, 0, calldatasize())
            hex"60203603"   // length = calldatasize() - 32
            hex"60205f51"   // offset = 32, verifier = mload(0)
            hex"b4"         // HASCLAIM(verifier, offset, length)
            hex"5f5260205ff3"; // return one word
        assembly ("memory-safe") {
            return(add(runtime, 32), mload(runtime))
        }
    }
}
