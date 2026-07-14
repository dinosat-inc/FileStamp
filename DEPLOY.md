# Deploying FileStamp

FileStamp has no constructor arguments, no owner, and no admin. Deploying it just
publishes the bytecode; the deployer address gains no special power over the
contract. The only thing the deployer determines is the contract's address
(derived from the deployer address and its nonce).

The build is pinned in [foundry.toml](foundry.toml) so the bytecode is
deterministic and verifiable:

- solc `0.8.36`
- optimizer on, 200 runs
- evm version `prague`

## Pre-flight

1. Build and test from a clean checkout:

   ```
   forge clean && forge build
   forge test
   ```

2. Confirm the deployer address and fund that exact address. Ethereum wallets use
   two different "first address" derivation paths, and they do not match:

   - Ledger Live and BIP44-Standard (MetaMask default): `m/44'/60'/0'/0/0`
   - Legacy (MEW / MyCrypto default): `m/44'/60'/0'/0` (a different address)

   Foundry's `--ledger` uses `m/44'/60'/0'/0/0`. Confirm the address shown on the
   Ledger screen matches the `$DEPLOYER` you set below, and fund that address. The
   only rule that matters: fund and deploy from the same address. The contract
   address is derived from the deployer and its nonce, so a different deployer only
   changes the contract's address, never its behaviour (the contract is ownerless).

3. Fund the deployer with a little ETH. The deploy costs about 330k gas.

4. Have ready:
   - an Etherscan API key (for source verification), and
   - the RPC URL you want to broadcast through.

## Deploy with a Ledger

Broadcast through an MEV-protected RPC (for example MEV Blocker
`https://rpc.mevblocker.io` or Flashbots Protect `https://rpc.flashbots.net`) so
the transaction is submitted privately rather than through the public mempool. A
plain contract creation has nothing to sandwich or front-run, so this is about
private submission, not MEV defense.

```
export DEPLOYER=0xYourLedgerFirstAddress
export MEV_RPC=https://rpc.mevblocker.io
export ETHERSCAN_API_KEY=yourkey

forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$MEV_RPC" \
  --ledger \
  --sender "$DEPLOYER" \
  --broadcast \
  --verify \
  --etherscan-api-key "$ETHERSCAN_API_KEY"
```

Confirm the transaction on the Ledger when prompted. To pin the derivation path
explicitly, add `--mnemonic-derivation-paths "m/44'/60'/0'/0/0"`.

The script asserts, after deployment, that the address has code and that the
registry reads empty. It prints the deployed address.

### GUI alternative (MyCrypto / MEW)

If you deploy through a wallet UI instead, first pick the derivation path whose
first address you funded: the "Ledger Live" option gives `m/44'/60'/0'/0/0`
(matching the CLI above), the legacy option gives `m/44'/60'/0'/0`. Confirm the
address on the device, use the contract-deploy screen, paste the creation bytecode
from `out/FileStamp.sol/FileStamp.json` (the `bytecode.object` field), leave the
constructor blank, sign with the Ledger, and broadcast through the same MEV RPC.
Then verify the source on Etherscan manually using the pinned settings above.

## After deploying

1. Verify the source on Etherscan (the `--verify` flag does this automatically;
   otherwise verify manually with the pinned solc, optimizer, and evm settings).

2. Update the address and start block everywhere it is referenced:
   - [frontend/app.js](frontend/app.js): `CONTRACT` and `DEPLOY_BLOCK` (the block
     the deploy landed in).
   - [README.md](README.md) and [frontend/README.md](frontend/README.md).
   - The footer contract links in [frontend/index.html](frontend/index.html),
     [frontend/privacy.html](frontend/privacy.html), and
     [frontend/terms.html](frontend/terms.html).
   - The address in the body of [frontend/terms.html](frontend/terms.html).

3. Open the frontend and confirm the Check tab reads the new contract and the
   footer link points at the new address.
