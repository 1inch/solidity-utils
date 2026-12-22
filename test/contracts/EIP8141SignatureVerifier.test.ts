import { ethers, loadFixture, setCode } from '../../src/hardhatHelpers.js';
import { expect } from '../../src/expect.js';

describe('EIP8141SignatureVerifier', function () {
    const verifier = ethers.toBeHex(1, 32);
    const key = ethers.toBeHex(42, 40);
    const digest = ethers.hashMessage('order');
    const tag = ethers.id('EIP8141Signature(bytes32 verifier, uint8 offset, bytes pubkey))').slice(0, 10);
    const signature = ethers.concat([tag, verifier, '0x08', key]);

    async function fixture() {
        const [maker, other] = await ethers.getSigners();
        const app = await ethers.deployContract('EIP8141SignatureVerifierTest');
        const registry = await ethers.getContractAt('EIP8141ClaimRegistry', await app.claimVerifier());
        const config = ethers.keccak256(ethers.AbiCoder.defaultAbiCoder().encode(
            ['address', 'bytes32', 'uint8', 'bytes'], [maker.address, verifier, 8, key],
        ));
        return { app, registry, maker, other, config };
    }

    it('keeps compact and full ECDSA signatures and ERC-1271 wallets', async function () {
        const { app, maker } = await loadFixture(fixture);
        const sig = await maker.signMessage('order');
        const wallet = await ethers.deployContract('ERC1271WalletMock', [maker.address]);
        expect(await app.verify(maker.address, digest, sig)).to.equal(true);
        expect(await app.verify(maker.address, digest, ethers.Signature.from(sig).compactSerialized)).to.equal(true);
        expect(await app.verify(await wallet.getAddress(), digest, sig)).to.equal(true);
    });

    it('returns false without opcode support even for a registered key', async function () {
        const { app, registry, maker } = await loadFixture(fixture);
        await registry.authorizeConfig(verifier, 8, key);
        expect(await app.verify(maker.address, digest, signature)).to.equal(false);
    });

    it('checks the exact claim for a registered maker until revocation', async function () {
        const { app, registry, maker, other, config } = await loadFixture(fixture);
        const wrapper = ethers.getCreateAddress({ from: await registry.getAddress(), nonce: 1 });
        const input = ethers.concat([verifier, '0x2828', key, ethers.toBeHex(0, 8), digest]);
        const mock = await ethers.deployContract('ClaimInputMock', [input]);
        await setCode(wrapper, await ethers.provider.getCode(await mock.getAddress()));
        expect(await app.verify(maker.address, digest, signature)).to.equal(false);
        await registry.authorizeConfig(verifier, 8, key);
        expect(await app.verify(maker.address, digest, signature)).to.equal(true);
        expect(await app.verify(other.address, digest, signature)).to.equal(false);
        expect(await app.verify(maker.address, ethers.id('other'), signature)).to.equal(false);
        expect(await app.verify(maker.address, ethers.ZeroHash, signature)).to.equal(false);
        await expect(registry.connect(other).revokeConfig(config)).to.be.revertedWithCustomError(registry, 'UnauthorizedRevoke');
        await registry.revokeConfig(config);
        expect(await app.verify(maker.address, digest, signature)).to.equal(false);
    });

    it('rejects configurations outside the claim format', async function () {
        const { registry } = await loadFixture(fixture);
        for (const invalid of [ethers.ZeroHash, ethers.toBeHex(1, 31), ethers.toBeHex(1, 65)]) {
            await expect(registry.authorizeConfig(verifier, 8, invalid)).to.be.revertedWithCustomError(registry, 'InvalidClaimConfig');
        }
        await expect(registry.authorizeConfig(verifier, 33, key)).to.be.revertedWithCustomError(registry, 'InvalidClaimConfig');
    });
});
