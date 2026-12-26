# Signing keys of an agent loop: issuance and rotation

Status: specification, 2026-11-17.

Each install has one signing key, kept in the Keychain and explicitly trusted in
Project Control. Keys are rotated with an overlap period.

An agent loop is a tool that runs coding agents in rounds, for example one that
writes and one that reviews, and that can sign a receipt of what came out.

This document defines the protocol for any such tool. Project Control already
implements the verifier side, and §8 points to that code. The signer side is not
part of this repository; §9 lists what it must do.

## 1. Terms

- **Install**: one installation of the tool in one macOS user account on one
  machine. A reinstall that loses the Keychain item, or a new machine, is a new
  install.
- **Signing key**: an Ed25519 key pair (RFC 8032) that belongs to exactly one
  install and one generation.
- **Key ID**: the `key_id` string in every receipt envelope. It names exactly
  one public key, permanently.
- **Trust registry**: Project Control's list of confirmed and revoked public
  keys (`AgentLoopTrustRegistry`), stored in the encrypted checkpoint.
- **Fingerprint**: the lowercase hex SHA-256 of the raw 32-byte public key,
  written as 16 space-separated groups of four characters
  (`AgentLoopTrustedKey.fingerprint`). For example, the 32 zero bytes give
  `6668 7aad f862 bd77 6c8f c18b 8e9f 8e20 0897 1485 6ee2 33b3 902a 591d 0d5f 2925`.

## 2. Invariants

1. An install signs with one key at a time. During a rotation it holds at most
   two: the current key and the next one.
2. A private key never leaves its install's Keychain. It is never written to a
   file, log, receipt, export, or backup, and never shared between installs or
   machines.
3. Project Control never trusts a key implicitly. There is no trust on first
   use, no key taken from a receipt, and no automatic rotation. Only the owner's
   explicit confirmation adds a key.
4. A key ID is bound to one public key forever. Confirming the same ID with a
   different key fails (`keyIDCollision`), and a revoked key can never be
   confirmed again (`keyAlreadyRevoked`).
5. Revocation is immediate and total. After it, Project Control rejects every
   receipt signed by that key, whatever its `emitted_at`. The signer controls
   that timestamp, so it is never a trust input.
6. A trusted key does not widen the tool's authority. Receipt claims still
   cannot clear owner, security, external, or release gates; `release_ready` is
   downgraded; and claims bind only to the exact current revision and
   working-tree fingerprint.

## 3. Key generation

On first use, each install:

1. Generates an Ed25519 key pair from the system CSPRNG (CryptoKit
   `Curve25519.Signing.PrivateKey()`).
2. Generates an install ID once, a random UUID. It is not secret and is
   stored beside the key.
3. Stores the 32-byte raw private key as a generic-password Keychain item:
   - a fixed service name of its own;
   - account set to the key ID;
   - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and
     `kSecAttrSynchronizable = false`, so the item neither syncs nor migrates
     to another device;
   - reads that do not allow authentication UI, as Project Control does for
     its own database key.
4. Names the key `al1:<install-id>:<generation>`, with the generation a decimal
   counter starting at 1. The ID must stay within 1,024 UTF-8 bytes and contain
   no control characters (the parser and registry limits).
5. Writes the public key to a regular file, either as the 32 raw bytes or as
   canonical Base64 text, no larger than 4 KiB (`AgentLoopKeyArtifactReader`).
6. Prints the key ID and the fingerprint (§1) on the signing machine.

## 4. Enrollment: explicit trust

1. On the signing machine, export the public-key file and note the key ID and
   fingerprint the install printed.
2. In Project Control, open Sources & Privacy → Agent loop receipts. Enter
   the key ID, choose the public-key file, and read the key ID and fingerprint
   in the confirmation dialog.
3. Choose Trust key only when both match exactly what the install printed. If
   the file arrived over any channel other than the same machine, compare the
   fingerprint over a separate authenticated channel first. The file is read
   once, when you choose it: the key trusted is exactly the key whose fingerprint
   the dialog showed, even if the file changes while the dialog is open.
4. Project Control records the confirmation time. The key then appears in the
   list with its fingerprint and state.

Each install is enrolled separately, so a portfolio can have several confirmed
keys: one per install, or two for an install that is rotating.

## 5. Signing

Receipts use envelope `project-control.agent-loop-envelope.v1` and algorithm
`Ed25519`. The signature covers the domain-separated input
`project-control-agent-loop-signature-v1` followed by the length-prefixed
schema version, algorithm, key ID, and exact payload bytes. The reference
implementation is `AgentLoopReceiptSigner`. An install signs with its current
key only.

## 6. Scheduled rotation with overlap

Rotate every 12 months, when the signer's key format changes, or when the
owner asks. A suspected compromise does not use this procedure; see §7.

1. **Prepare.** The install generates generation *n+1* and stores it in the
   Keychain. It keeps generation *n* and continues signing with it.
2. **Enroll.** The owner trusts *n+1* using §4. Both keys are now confirmed,
   which starts the overlap period.
3. **Switch.** The install cannot see Project Control's registry, so it asks
   the owner to confirm the enrollment. Once confirmed, it signs every new
   receipt with *n+1*.
4. **Drain.** During the overlap, the owner imports any outstanding receipts
   signed with *n*. The default overlap is 14 days and must be long enough for
   every such receipt.
5. **Retire.** The owner revokes *n* in Project Control, and the install
   deletes *n*'s private key from its Keychain. Revocation rejects receipts
   regardless of `emitted_at`, so a receipt signed with *n* but not imported
   in time is rejected. If it still matters, the install re-issues it with
   *n+1* against current evidence.
6. **Record.** Keep the key IDs, fingerprints, enrollment times, and
   revocation times in the operations evidence.

If the install never switches, its receipts fail after step 5 with a visible
revoked-key error. Nothing is trusted silently.

## 7. Compromise, loss, and decommissioning

- **Suspected compromise** (exposed private key, lost or stolen machine,
  malware):
  1. Revoke the key at once, with no overlap.
  2. Generate and enroll a new key using §3 and §4. Use a new install ID if the
     machine itself is untrusted.
  3. Review the receipts imported with that key since the suspected time.
     The ledger keys each receipt by its signed bytes, signature, and key ID.
     Where an imported claim must be overridden, record an owner gate or
     blocker decision.
  4. Claims from receipts could never clear a protected gate, which limits the
     damage.
- **Lost key** (Keychain item deleted, reinstall, new machine): treat it as a
  new install. Generate and enroll a new key, then revoke the old key ID once
  its outstanding receipts are imported, or immediately if none are needed.
- **Decommissioning an install**: revoke its key and delete its Keychain item.

## 8. Verifier behavior in Project Control (implemented)

| Rule | Code | Tests |
|---|---|---|
| Explicit confirmation only; key ID ≤ 1 KiB without control characters; a valid 32-byte Ed25519 key; ID-to-key collisions rejected; sticky revocation | `AgentLoopTrustRegistry` in `Sources/ProjectControlCore/AgentLoop/AgentLoopReceiptVerification.swift` | `Tests/ProjectControlCoreTests/AgentLoopReceiptTests.swift`, `AgentLoopKeyArtifactReaderTests.swift` |
| Bounded public-key artifact: regular non-symlink file ≤ 4 KiB, raw or canonical Base64 | `Sources/ProjectControlCore/AgentLoop/AgentLoopKeyArtifactReader.swift` | `AgentLoopKeyArtifactReaderTests.swift` |
| Fingerprint shown before trust and beside each trusted key | `AgentLoopTrustedKey.fingerprint`; trust dialog and key list in `Sources/ProjectControlApp/SourcesView.swift` | "the public-key fingerprint is the grouped SHA-256 of the raw key" |
| Verification order: unknown key → revoked key → signature over the exact domain-separated bytes → project → revision and working-tree binding → claim policy | `AgentLoopReceiptVerifier.verify` | `AgentLoopReceiptTests.swift` |
| Rotation: two confirmed generations both verify; after revocation only the new one does; the old one cannot be re-trusted | registry and verifier above | "key rotation overlaps two confirmed keys, then revocation retires the old one" |
| Revocation belongs to the public key: a revoked key cannot be trusted again under any ID; one key is trusted under one ID; revoking works even with a clock behind the confirmation time; restoring an older backup or kit keeps every current revocation | `AgentLoopTrustRegistry.confirm`, `revoke`, `mergingRevocations`; `DurableApplicationState.preparedForRestore` | "Revocation belongs to the key…", "A restored checkpoint keeps current revocations…" |
| Small-order Ed25519 public keys (under which a constant forgery verifies) are refused | `AgentLoopTrustRegistry.validPublicKey` | "Small-order Ed25519 public keys…" |
| `emitted_at` is never a trust input: every fact from a receipt is placed at verification time | `VerifiedAgentLoopReceipt.normalizedRecords` | "A receipt's signer-controlled emitted_at never places its facts in time" |
| The owner chooses which project a receipt is for; the receipt must name that project, and only Local Git evidence defines its current revision | `PortfolioModel.importAgentLoopReceipt(from:for:)`, `repositoryState(for:)` | verifier `projectMismatch` |
| Replay and receipt-ID collision | `AgentLoopReceiptLedger` | `AgentLoopIngestionPlannerTests.swift` |

## 9. Open items

- **The signer side.** It must implement §3–§7. This repository cannot
  verify that. The acceptance evidence is a rotation run with a real install:
  both fingerprints recorded, both keys verifying during the overlap, and the
  revoked key rejected afterwards.
- **Project Control follow-ups.** Neither exists yet:
  - a bulk retraction of every observation imported with one key, which would
    speed up compromise response;
  - a reminder when a confirmed key is older than the rotation interval.
