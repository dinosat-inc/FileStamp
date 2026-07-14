"use strict";

// Config
const CONTRACT = "0x93C4c17E33d4E528B11B46705f5Ce9d4a88E9229";
const CHAIN_ID = 1n; // Ethereum mainnet
const DEPLOY_BLOCK = 25527347; // first block with events
const STORAGE_KEY = "filestamp.history.v1";
const PENDING_KEY = "filestamp.pending.v1";
const ESKEY_STORAGE = "filestamp.etherscanKey.v1";

// Fallback maturity if the on-chain constant cannot be read. Matches the
// contract's MIN_COMMIT_AGE.
let minCommitAge = 60;

// Etherscan v2 API for the on-chain history (logs over old blocks, which
// free public RPCs reject as archive requests).
const ESCAN = "https://api.etherscan.io/v2/api";

// Public endpoints used for free reads (verify + pre-checks), tried in order.
const READ_RPCS = [
  "https://ethereum-rpc.publicnode.com",
  "https://eth.drpc.org",
  "https://eth-mainnet.public.blastapi.io",
  "https://eth-pokt.nodies.app",
];

const ABI = [
  "function commit(bytes32 commitment)",
  "function reveal(bytes32 hash, bytes32 salt)",
  "function commitmentFor(bytes32 hash, address creator, bytes32 salt) pure returns (bytes32)",
  "function verify(bytes32 hash) view returns (address creator, uint96 timestamp)",
  "function MIN_COMMIT_AGE() view returns (uint256)",
  "event Committed(bytes32 indexed commitment, address indexed committer, uint96 timestamp)",
  "event Stamped(bytes32 indexed hash, address indexed creator, uint96 timestamp)",
  "error AlreadyCommitted(bytes32 commitment)",
  "error UnknownCommitment(bytes32 commitment)",
  "error CommitmentNotMature(bytes32 commitment)",
  "error AlreadyStamped(bytes32 hash)",
];

// State
let signer = null;
let account = null;
let stampHash = null; // hash of the file currently staged in the Stamp tab

// Tiny helpers
const $ = (id) => document.getElementById(id);
const short = (s) => (s ? s.slice(0, 10) + "…" + s.slice(-8) : "");
const shortAddr = (a) => (a ? a.slice(0, 6) + "…" + a.slice(-4) : "");
const fmtSize = (n) =>
  n < 1024 ? n + " B" : n < 1048576 ? (n / 1024).toFixed(1) + " KB" : (n / 1048576).toFixed(1) + " MB";
const fmtDate = (unix) => new Date(Number(unix) * 1000).toLocaleString();
const nowSec = () => Math.floor(Date.now() / 1000);
const txUrl = (h) => "https://etherscan.io/tx/" + h;
const addrUrl = (a) => "https://etherscan.io/address/" + a;
const sameAddr = (a, b) => !!a && !!b && a.toLowerCase() === b.toLowerCase();

async function hashFile(file) {
  const bytes = new Uint8Array(await file.arrayBuffer());
  return ethers.keccak256(bytes);
}

function randomSalt() {
  return ethers.hexlify(ethers.randomBytes(32));
}

// Mirror of the contract's commitmentFor: keccak256(abi.encode(hash, creator, salt)).
function computeCommitment(hash, creator, salt) {
  return ethers.keccak256(
    ethers.AbiCoder.defaultAbiCoder().encode(["bytes32", "address", "bytes32"], [hash, creator, salt])
  );
}

// Providers
// Read-only contract on mainnet, independent of the connected wallet's network.
let _readContract = null;
async function readContract() {
  if (_readContract) return _readContract;
  for (const url of READ_RPCS) {
    try {
      const provider = new ethers.JsonRpcProvider(url, 1);
      await provider.getBlockNumber(); // probe
      _readContract = new ethers.Contract(CONTRACT, ABI, provider);
      return _readContract;
    } catch (_) {
      // try next endpoint
    }
  }
  throw new Error("Could not reach any Ethereum RPC. Check your connection.");
}

async function loadMinCommitAge() {
  try {
    const rc = await readContract();
    minCommitAge = Number(await rc.MIN_COMMIT_AGE());
  } catch (_) {
    // keep the fallback
  }
}

// Wallet
async function connect() {
  if (!window.ethereum) {
    alert("No Ethereum wallet found. Install MetaMask to stamp files.");
    return;
  }
  const browser = new ethers.BrowserProvider(window.ethereum);
  await browser.send("eth_requestAccounts", []);

  const net = await browser.getNetwork();
  if (net.chainId !== CHAIN_ID) {
    try {
      await window.ethereum.request({
        method: "wallet_switchEthereumChain",
        params: [{ chainId: "0x1" }],
      });
    } catch (e) {
      setNet("warn", "Wrong network");
      alert("Please switch your wallet to Ethereum mainnet.");
      return;
    }
  }

  await syncWallet();
}

// Reflect the wallet's current account and network in the UI. Reads accounts
// without prompting, so it is safe on page load and on wallet events.
async function syncWallet() {
  if (!window.ethereum) return;
  try {
    const browser = new ethers.BrowserProvider(window.ethereum);
    const accounts = await browser.send("eth_accounts", []);
    if (accounts.length === 0) {
      signer = null;
      account = null;
      $("connectBtn").textContent = "Connect Wallet";
      setNet("", "network");
      return;
    }
    const net = await browser.getNetwork();
    signer = await browser.getSigner();
    account = await signer.getAddress();
    $("connectBtn").textContent = shortAddr(account);
    const onMainnet = net.chainId === CHAIN_ID;
    setNet(onMainnet ? "ok" : "warn", onMainnet ? "Mainnet" : "Wrong network");
  } catch (_) {
    // A read failure here should never break the page; keep the current UI.
  }
}

function setNet(state, title) {
  const dot = $("netDot");
  dot.className = "dot " + state;
  dot.title = title;
}

// Local history (filename memory)
function loadLocal() {
  try {
    return JSON.parse(localStorage.getItem(STORAGE_KEY)) || [];
  } catch {
    return [];
  }
}
function saveLocal(list) {
  localStorage.setItem(STORAGE_KEY, JSON.stringify(list));
}
function rememberFile(entry) {
  const list = loadLocal();
  if (!list.some((e) => e.hash === entry.hash)) {
    list.unshift(entry);
    saveLocal(list);
  }
}
function localNameFor(hash) {
  const e = loadLocal().find((x) => x.hash.toLowerCase() === hash.toLowerCase());
  return e ? e.name : null;
}

// Pending commitments (awaiting reveal). The salt lives only here, in this
// browser: losing it before revealing just means re-committing with a new salt.
function loadPending() {
  try {
    return JSON.parse(localStorage.getItem(PENDING_KEY)) || [];
  } catch {
    return [];
  }
}
function savePending(list) {
  localStorage.setItem(PENDING_KEY, JSON.stringify(list));
}
function addPending(entry) {
  const list = loadPending();
  list.unshift(entry);
  savePending(list);
}
function removePendingBySalt(salt) {
  savePending(loadPending().filter((p) => p.salt !== salt));
}
function findPending(hash, creator) {
  return loadPending().findIndex((p) => sameAddr(p.hash, hash) && sameAddr(p.creator, creator));
}

// Stamp tab
async function onStampFile(file) {
  if (!file) return;
  stampHash = await hashFile(file);
  $("stampInfo").classList.remove("hidden");
  $("stampInfo").innerHTML = `
    <div class="row"><span class="label">File</span><span>${escapeHtml(file.name)}</span></div>
    <div class="row"><span class="label">Size</span><span>${fmtSize(file.size)}</span></div>
    <div class="row"><span class="label">keccak256</span><span class="mono">${stampHash}</span></div>
  `;
  $("stampBtn").disabled = false;
  $("stampStatus").textContent = "";
  $("stampStatus").className = "status";
  $("stampFile").dataset.name = file.name;
  $("stampFile").dataset.size = file.size;
}

// Step 1: publish the blinded commitment.
async function doCommit() {
  if (!stampHash) return;
  const status = $("stampStatus");
  const btn = $("stampBtn");

  // Lock the button for the whole flow so a second click cannot fire a
  // duplicate commit while the first is confirming or mining.
  btn.disabled = true;
  try {
    if (!signer) {
      await connect();
      if (!signer) return;
    }

    // Pre-check so we never send a transaction that is guaranteed to revert.
    status.className = "status";
    status.innerHTML = `<span class="spinner"></span>Checking if already stamped…`;
    const rc = await readContract();
    const existing = await rc.verify(stampHash);
    if (existing.creator !== ethers.ZeroAddress) {
      status.className = "status bad";
      status.innerHTML = `Already stamped by ${shortAddr(existing.creator)} on ${fmtDate(existing.timestamp)}. A hash can never be overwritten.`;
      return;
    }

    // Already committed this hash from this wallet? Skip straight to reveal.
    if (findPending(stampHash, account) !== -1) {
      status.className = "status";
      status.textContent = "You already committed this hash. Reveal it below once the wait is up.";
      renderPending();
      return;
    }

    const salt = randomSalt();
    const commitment = computeCommitment(stampHash, account, salt);
    const c = new ethers.Contract(CONTRACT, ABI, signer);

    status.innerHTML = `<span class="spinner"></span>Confirm the commit in your wallet…`;
    const tx = await c.commit(commitment);
    status.innerHTML = `<span class="spinner"></span>Committing… <a href="${txUrl(tx.hash)}" target="_blank" rel="noopener">${short(tx.hash)}</a>`;
    const receipt = await tx.wait();

    // Anchor the countdown to the commit block's own timestamp.
    let committedAt = nowSec();
    try {
      const blk = await signer.provider.getBlock(receipt.blockNumber);
      if (blk?.timestamp) committedAt = Number(blk.timestamp);
    } catch (_) {
      // fall back to local time
    }

    addPending({
      hash: stampHash,
      salt,
      creator: account,
      name: $("stampFile").dataset.name || "unknown",
      size: Number($("stampFile").dataset.size || 0),
      committedAt,
      commitTx: receipt.hash,
    });

    status.className = "status ok";
    status.innerHTML = `<strong>Committed.</strong> Wait about a minute, then reveal below to finalize.`;
    renderPending();
  } catch (err) {
    status.className = "status bad";
    status.textContent = "Failed: " + readableError(err);
  } finally {
    btn.disabled = false;
  }
}

// Step 2: reveal a matured commitment and finalize the stamp. Keyed by the
// unique salt so a re-render cannot make the action target the wrong entry.
async function doReveal(salt) {
  const p = loadPending().find((x) => x.salt === salt);
  if (!p) return;
  const status = $("stampStatus");

  if (!signer) {
    await connect();
    if (!signer) return;
  }
  if (!sameAddr(account, p.creator)) {
    status.className = "status bad";
    status.textContent = `Reveal must come from the committing wallet (${shortAddr(p.creator)}). Switch accounts and try again.`;
    return;
  }

  try {
    const c = new ethers.Contract(CONTRACT, ABI, signer);
    status.className = "status";
    status.innerHTML = `<span class="spinner"></span>Confirm the reveal in your wallet…`;
    const tx = await c.reveal(p.hash, p.salt);
    status.innerHTML = `<span class="spinner"></span>Revealing… <a href="${txUrl(tx.hash)}" target="_blank" rel="noopener">${short(tx.hash)}</a>`;
    const receipt = await tx.wait();

    rememberFile({
      hash: p.hash,
      name: p.name,
      size: p.size,
      txHash: receipt.hash,
      creator: p.creator,
      stampedAt: p.committedAt, // the on-chain record keeps the commit time
    });
    removePendingBySalt(p.salt);

    status.className = "status ok";
    status.innerHTML = `<strong>Stamped.</strong> <a href="${txUrl(receipt.hash)}" target="_blank" rel="noopener">View transaction</a>`;
    renderLocal();
    renderPending();
  } catch (err) {
    status.className = "status bad";
    status.textContent = "Failed: " + readableError(err);
  }
}

function renderPending() {
  const wrap = $("pendingWrap");
  const list = $("pendingList");
  const items = loadPending();
  if (items.length === 0) {
    wrap.classList.add("hidden");
    list.innerHTML = "";
    return;
  }
  wrap.classList.remove("hidden");
  const now = nowSec();

  list.innerHTML = items
    .map((p) => {
      const name = localNameFor(p.hash) || p.name;
      const matureAt = p.committedAt + minCommitAge;
      const remaining = matureAt - now;
      const ready = remaining <= 0;
      const commitLink = p.commitTx
        ? `· <a href="${txUrl(p.commitTx)}" target="_blank" rel="noopener">commit</a>`
        : "";
      const button = ready
        ? `<button class="btn primary small" data-reveal="${p.salt}">Reveal &amp; stamp</button>`
        : `<button class="btn small" disabled>Reveal in ${remaining}s</button>`;
      return `<div class="item">
        <div class="top">
          <span class="name">${name ? escapeHtml(name) : `<span class="hash">${short(p.hash)}</span>`}</span>
          <span class="time">committed ${fmtDate(p.committedAt)}</span>
        </div>
        <div class="meta">
          by <span class="mono">${shortAddr(p.creator)}</span>
          ${commitLink}
          · <span class="mono">${short(p.hash)}</span>
        </div>
        <div class="meta" style="margin-top: 9px; display: flex; gap: 10px; align-items: center">
          ${button}
          <button class="btn ghost small" data-forget="${p.salt}">Discard</button>
        </div>
      </div>`;
    })
    .join("");
}

// Check tab
async function checkHash(hash) {
  const box = $("checkResult");
  if (!ethers.isHexString(hash, 32)) {
    box.innerHTML = `<div class="card notfound">That is not a valid 32-byte hash.</div>`;
    return;
  }
  box.innerHTML = `<div class="card"><span class="spinner"></span>Looking up…</div>`;
  try {
    const rc = await readContract();
    const res = await rc.verify(hash);
    const name = localNameFor(hash);
    if (res.creator === ethers.ZeroAddress) {
      box.innerHTML = `<div class="card notfound">
        <div><strong>Not stamped.</strong></div>
        <div class="row"><span class="label">Hash</span><span class="mono">${hash}</span></div>
        ${name ? `<div class="row"><span class="label">Local file</span><span>${escapeHtml(name)}</span></div>` : ""}
      </div>`;
    } else {
      box.innerHTML = `<div class="card found">
        <div><strong>Stamped</strong></div>
        ${name ? `<div class="row"><span class="label">File</span><span>${escapeHtml(name)}</span></div>` : ""}
        <div class="row"><span class="label">Creator</span><span><a href="${addrUrl(res.creator)}" target="_blank" rel="noopener">${res.creator}</a></span></div>
        <div class="row"><span class="label">When</span><span>${fmtDate(res.timestamp)}</span></div>
        <div class="row"><span class="label">Hash</span><span class="mono">${hash}</span></div>
      </div>`;
    }
  } catch (err) {
    box.innerHTML = `<div class="card notfound">Lookup failed: ${escapeHtml(readableError(err))}</div>`;
  }
}

// History tab
function getEsKey() {
  return (localStorage.getItem(ESKEY_STORAGE) || "").trim();
}
function setEsKey(k) {
  localStorage.setItem(ESKEY_STORAGE, (k || "").trim());
}

async function loadOnchain() {
  const box = $("onchainList");
  const key = getEsKey();
  if (!key) {
    box.innerHTML = `<div class="empty">Add an Etherscan API key above to load the on-chain history.</div>`;
    return;
  }
  box.innerHTML = `<div class="empty"><span class="spinner"></span>Reading the chain…</div>`;
  try {
    const topic0 = ethers.id("Stamped(bytes32,address,uint96)");
    const PAGE_SIZE = 1000; // Etherscan caps a getLogs response at 1000 records
    const MAX_PAGES = 20; // bound how many requests one load can make

    const raw = [];
    let truncated = false;
    for (let page = 1; page <= MAX_PAGES; page++) {
      const url =
        `${ESCAN}?chainid=1&module=logs&action=getLogs&address=${CONTRACT}` +
        `&topic0=${topic0}&fromBlock=${DEPLOY_BLOCK}&toBlock=latest` +
        `&page=${page}&offset=${PAGE_SIZE}&apikey=${encodeURIComponent(key)}`;
      const data = await fetch(url).then((r) => r.json());

      // status "1" => results; "0" + "No records found" => empty; anything else is an error.
      if (data.status !== "1") {
        // On page 1 this means no stamps or a real error; on later pages it just means we ran out.
        if (page === 1) {
          if (/no records/i.test(data.message || "")) {
            box.innerHTML = `<div class="empty">No stamps yet. Be the first.</div>`;
          } else {
            box.innerHTML = `<div class="empty">Etherscan: ${escapeHtml(data.result || data.message || "request failed")}</div>`;
          }
          return;
        }
        break;
      }

      const batch = Array.isArray(data.result) ? data.result : [];
      raw.push(...batch);
      if (batch.length < PAGE_SIZE) break;
      if (page === MAX_PAGES) truncated = true;
    }

    const iface = new ethers.Interface(ABI);
    const events = raw
      .map((log) => {
        const p = iface.parseLog({ topics: log.topics, data: log.data });
        // hash/creator/timestamp are ABI-decoded and type-safe; txHash arrives raw
        // from the API, so validate it before it can reach an href.
        const txHash = ethers.isHexString(log.transactionHash, 32) ? log.transactionHash : null;
        return {
          hash: p.args.hash,
          creator: p.args.creator,
          timestamp: p.args.timestamp,
          txHash,
          block: Number(log.blockNumber),
          logIndex: Number(log.logIndex),
        };
      })
      .sort((a, b) => b.block - a.block || b.logIndex - a.logIndex); // newest first

    const note = truncated
      ? `<div class="empty">Showing the first ${events.length} stamps. Use the Check tab to verify any specific file.</div>`
      : "";

    box.innerHTML =
      note +
      events
        .map((ev) => {
          const name = localNameFor(ev.hash);
          const txLink = ev.txHash
            ? `<a href="${txUrl(ev.txHash)}" target="_blank" rel="noopener">tx</a>`
            : `<span class="mono">tx</span>`;
          return `<div class="item">
          <div class="top">
            <span class="name">${name ? escapeHtml(name) : `<span class="hash">${short(ev.hash)}</span>`}</span>
            <span class="time">${fmtDate(ev.timestamp)}</span>
          </div>
          <div class="meta">
            by <a href="${addrUrl(ev.creator)}" target="_blank" rel="noopener">${shortAddr(ev.creator)}</a>
            · ${txLink}
            · <span class="mono">${short(ev.hash)}</span>
          </div>
        </div>`;
        })
        .join("");
  } catch (err) {
    box.innerHTML = `<div class="empty">Could not load history: ${escapeHtml(readableError(err))}</div>`;
  }
}

function renderLocal() {
  const box = $("localList");
  const list = loadLocal();
  if (list.length === 0) {
    box.innerHTML = `<div class="empty">Files you stamp here will appear with their names.</div>`;
    return;
  }
  box.innerHTML = list
    .map(
      (e) => `<div class="item">
        <div class="top">
          <span class="name">${escapeHtml(e.name)}</span>
          <span class="time">${fmtDate(e.stampedAt)}</span>
        </div>
        <div class="meta">
          ${e.size ? fmtSize(e.size) + " · " : ""}
          ${e.txHash ? `<a href="${txUrl(e.txHash)}" target="_blank" rel="noopener">tx</a> · ` : ""}
          <span class="mono">${short(e.hash)}</span>
        </div>
      </div>`
    )
    .join("");
}

// Misc
function readableError(err) {
  const name = err?.revert?.name;
  if (name === "AlreadyStamped") return "this hash is already stamped.";
  if (name === "AlreadyCommitted") return "this commitment already exists. Reveal it once it matures.";
  if (name === "UnknownCommitment") return "no matching commitment. Commit from this wallet first.";
  if (name === "CommitmentNotMature") return "the commitment is not mature yet. Wait a few more seconds.";
  if (err?.code === "ACTION_REJECTED") return "you rejected the transaction.";
  return err?.shortMessage || err?.message || String(err);
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function wireDropzone(zoneId, inputId, onFile) {
  const zone = $(zoneId);
  const input = $(inputId);
  zone.addEventListener("click", () => input.click());
  input.addEventListener("change", () => onFile(input.files[0]));
  zone.addEventListener("dragover", (e) => {
    e.preventDefault();
    zone.classList.add("drag");
  });
  zone.addEventListener("dragleave", () => zone.classList.remove("drag"));
  zone.addEventListener("drop", (e) => {
    e.preventDefault();
    zone.classList.remove("drag");
    if (e.dataTransfer.files[0]) onFile(e.dataTransfer.files[0]);
  });
}

// Init
function init() {
  // Tabs
  document.querySelectorAll(".tab").forEach((tab) => {
    tab.addEventListener("click", () => {
      document.querySelectorAll(".tab").forEach((t) => t.classList.remove("active"));
      document.querySelectorAll(".panel").forEach((p) => p.classList.remove("active"));
      tab.classList.add("active");
      $(tab.dataset.tab).classList.add("active");
      if (tab.dataset.tab === "history") loadOnchain();
    });
  });

  // Stamp
  wireDropzone("stampDrop", "stampFile", onStampFile);
  $("stampBtn").addEventListener("click", doCommit);
  $("pendingList").addEventListener("click", (e) => {
    const reveal = e.target.closest("[data-reveal]");
    const forget = e.target.closest("[data-forget]");
    if (reveal) {
      doReveal(reveal.dataset.reveal);
    } else if (forget) {
      if (confirm("Discard this pending commit? The on-chain commit stays, but you lose the salt needed to reveal it.")) {
        removePendingBySalt(forget.dataset.forget);
        renderPending();
      }
    }
  });
  // Keep the reveal countdowns live.
  setInterval(renderPending, 1000);

  // Check
  wireDropzone("checkDrop", "checkFile", async (f) => {
    if (!f) return;
    const h = await hashFile(f);
    $("checkHash").value = h;
    checkHash(h);
  });
  $("checkBtn").addEventListener("click", () => checkHash($("checkHash").value.trim()));
  $("checkHash").addEventListener("keydown", (e) => {
    if (e.key === "Enter") checkHash($("checkHash").value.trim());
  });

  // History
  $("esKey").value = getEsKey();
  const saveKey = () => {
    setEsKey($("esKey").value);
    loadOnchain();
  };
  $("esKeySave").addEventListener("click", saveKey);
  $("esKey").addEventListener("keydown", (e) => {
    if (e.key === "Enter") saveKey();
  });
  $("refreshBtn").addEventListener("click", loadOnchain);
  $("clearLocalBtn").addEventListener("click", () => {
    if (confirm("Clear locally remembered filenames? On-chain stamps are unaffected.")) {
      localStorage.removeItem(STORAGE_KEY);
      renderLocal();
    }
  });

  // Wallet
  $("connectBtn").addEventListener("click", connect);
  if (window.ethereum) {
    window.ethereum.on?.("accountsChanged", syncWallet);
    window.ethereum.on?.("chainChanged", syncWallet);
    syncWallet(); // restore an already-authorized connection on load
  }

  // Footer
  const link = $("contractLink");
  link.href = addrUrl(CONTRACT);
  link.textContent = CONTRACT;

  loadMinCommitAge();
  renderLocal();
  renderPending();
}

init();
