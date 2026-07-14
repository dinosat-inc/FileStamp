# FileStamp frontend

A small static web app for the FileStamp registry on Ethereum mainnet
([`0x93C4c17E33d4E528B11B46705f5Ce9d4a88E9229`](https://etherscan.io/address/0x93C4c17E33d4E528B11B46705f5Ce9d4a88E9229)).

<p align="center"><img src="logo.svg" alt="FileStamp logo" width="96" /></p>

No build step. Plain HTML with a vendored copy of [ethers v6](https://docs.ethers.org)
in `vendor/`, so nothing is loaded from a CDN.

## Run

A wallet like MetaMask only injects into pages served over `http`, so use a local
server rather than opening the file directly:

```
cd frontend
python3 -m http.server 8000
```

Then open http://localhost:8000.

## What it does

- **Stamp**: pick a file, it is hashed locally with `keccak256`, and only the
  hash is written on-chain. Stamping is a two-step commit-reveal that defeats
  front-running: first `commit(bytes32)` publishes a blinded commitment, then,
  about a minute later, `reveal(bytes32,bytes32)` finalizes the stamp. The app
  keeps the pending commit (with its secret salt) in `localStorage` and shows a
  countdown until you can reveal; reveal from the same wallet that committed. The
  file never leaves your browser. Both steps are real mainnet transactions and
  cost gas.
- **Check**: drop the same file, or paste a hash, to read `verify(bytes32)` and
  see whether, when, and by whom it was stamped. Free, no wallet needed.
- **History**: lists `Stamped` events (hash, creator, time). Reading old logs
  needs an archive-capable source, so this tab uses the
  [Etherscan API](https://etherscan.io/myapikey). Paste a free key in the History
  tab; it is stored only in your browser's `localStorage`. Stamp and Check work
  without it.

## Filenames and privacy

The contract stores only the hash, never the file, and a hash cannot be reversed
into its file. So the global history shows hashes, not filenames.

Filenames appear only for files you stamp from this browser: the app keeps a
local `hash` to `filename` map in `localStorage`. Clearing it (History, then
Clear) removes the labels but never touches the on-chain record.

## Hashing convention

Hashes are `keccak256(file bytes)`. Anyone checking a file must use the same
algorithm to get a matching hash.

## Design

A light, single-column layout on a paper-toned background with a blue accent.
Type is [Space Grotesk](https://fonts.google.com/specimen/Space+Grotesk) for
display, [Inter](https://fonts.google.com/specimen/Inter) for body, and
[JetBrains Mono](https://fonts.google.com/specimen/JetBrains+Mono) for hashes.
The fonts are self-hosted in `fonts/`. All styling is in [styles.css](styles.css)
with no framework, and motion is disabled under `prefers-reduced-motion`.

## Logo and icons

The mark is a seal-style squircle holding a ring and a diamond core: the diamond
nods to a stamp's impression, the ring to a wax seal.

- [logo.svg](logo.svg): the full mark, used in the header, footer, and READMEs.
- [favicon.svg](favicon.svg): a simpler mark that stays legible at tab size.
- `favicon.png`, `apple-touch-icon.png`, and the `icon-*.png` set: PNG fallbacks
  and PWA icons for older browsers, iOS home screens, and app installs.

All are wired in [index.html](index.html) and [site.webmanifest](site.webmanifest).
