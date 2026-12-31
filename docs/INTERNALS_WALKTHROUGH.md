# Anvil Internals Walkthrough: The Lifecycle of a Revision

This document provides a low-level, step-by-step trace through memory, disk I/O, and data structures during three fundamental version control operations in Anvil:
1. `anvil commit` (Snapshot creation)
2. `anvil merge` (Three-way reconciliation)
3. `anvil push` (Network packfile streaming)

---

## 1. Anatomy of `anvil commit`

When the user runs `anvil commit -m "feat: parse tokens"`, the following sequence of operations occurs:

```
[ Working Copy ] ---- modified files ----> [ Staging Index (DIRC) ]
                                                    |
                                            write-tree traversal
                                                    v
[ Object Database ] <--- write blobs & trees --- [ In-Memory Tree Hierarchy ]
        |
        +-- create commit object (pointing to root tree + parent commits)
        |
        +-- atomic write loose commit (.anvil/objects/xx/yyyy...)
        |
[ Reference Manager ] <--- update symref/ref (refs/heads/main)
        |
[ Reference Log ] <--- append history entry (.anvil/logs/refs/heads/main)
```

### Step 1: Synthesizing the Tree Hierarchy (`write-tree`)
1. The engine locks `.anvil/index` and loads all sorted `TIndexEntry` records into memory.
2. Anvil scans file paths hierarchically. For entries sharing directory prefixes (e.g. `src/crypto/anvil_sha1.pas`), it groups entries and recursively instantiates `TTreeObject` instances.
3. For each subdirectory:
   - Serializes entries into the canonical binary tree format: `[octal_mode] [space] [filename] [\0] [binary_hash]`.
   - Computes the SHA-1 or SHA-256 digest of `tree <size>\0<payload>`.
   - Writes loose object to disk if not already present in the ODB.
   - Embeds the subtree's hash and mode (`040000`) into the parent tree.
4. Emits the single 40-character hexadecimal root tree hash.

### Step 2: Assembling the Commit Object
1. Allocates `TCommitObject`.
2. Sets `TreeId` to the newly minted root tree hash.
3. Resolves the current `HEAD` reference (e.g. `refs/heads/main`). If `HEAD` points to an existing commit, adds that hash to `ParentIds`.
4. Populates author and committer identities with current UNIX epoch seconds and local timezone offset.
5. Appends commit message text.
6. Serializes into commit format:
   ```
   commit <size>\0
   tree <root_tree_id>
   parent <parent_id>
   author Aneesh Krishna <aneesh@example.com> 1700000000 -0500
   committer Aneesh Krishna <aneesh@example.com> 1700000000 -0500

   feat: parse tokens
   ```
7. Compresses via DEFLATE and writes to `.anvil/objects/xx/yyyy...` using atomic file renaming.

### Step 3: Reference and Reflog Update
1. Atomically updates `.anvil/refs/heads/main` to contain the new commit hash followed by a newline.
2. Opens `.anvil/logs/refs/heads/main` and appends a single reflog entry:
   `[old_hash] [new_hash] Aneesh Krishna <aneesh@example.com> 1700000000 -0500\tcommit: feat: parse tokens\n`.

---

## 2. Anatomy of `anvil merge`

When the user runs `anvil merge feature-branch` from `main`:

```
           (O) Merge Base (LCA)
          /   \
         /     \
  (A) HEAD      (B) Feature Branch
         \     /
          \   /
           (M) Merge Commit
```

### Step 1: Discovering the Merge Base
1. Loads target commit $A$ (`HEAD`) and incoming commit $B$ (`refs/heads/feature-branch`).
2. Instantiates `TLcaFinder`.
3. Traverses the commit DAG backward using generation numbers and priority queues.
4. Identifies ancestor commit $O$ where histories diverged.
5. If $O = B$, the current branch is already up to date (no-op).
6. If $O = A$, Anvil performs a **fast-forward**: updates `refs/heads/main` directly to $B$ and checks out $B$'s tree.

### Step 2: Three-Way Tree Traversal
If histories have genuinely diverged:
1. `TTreeMerger` loads root trees for $O$, $A$, and $B$.
2. Recursively walks directory entries in lockstep:
   - File exists in $A$ and $B$ with different hashes: triggers three-way file merge.
   - File added only in $B$: accepted into working tree and index.
   - File deleted only in $B$: deleted from working tree and index.

### Step 3: File Reconciliation and Conflict Handling
For modified files:
1. Reads raw blob payloads for ancestor, ours, and theirs.
2. Invokes `ThreeWayMergeStrings(AncestorText, OurText, TheirText)`.
3. If changes affect distinct line ranges, clean merged text is written to disk and staged at Stage 0.
4. If overlapping edits conflict:
   - Emits diff3 markers into the working tree file.
   - Writes ancestor blob to Stage 1, our blob to Stage 2, and their blob to Stage 3 in `.anvil/index`.
   - Signals conflict state to user and halts commit progression until resolved.

---

## 3. Anatomy of the experimental stream push

The Pascal library has stream-level client and server methods. The CLI does not expose a remote push command. The integration fixture in `tests/unit/test_protocol.pas` drives the exchange sequentially via memory streams:

```
TWireServer.ServiceReceivePack(empty request, advertisement)
TWireClient.Push(advertisement, command + bundle request)
TWireServer.ServiceReceivePack(request, status response)
Verify server object database and reference directly
```

1. The server advertises its references with pkt-line framing; the client emits the old/new object IDs and requested ref.
2. The client builds pack and index files from its commit-walker/object traversal, then writes an eight-byte length prefix followed by the pack and index bytes.
3. The server reads the supplied stream into a buffer, installs the custom bundle and refreshes its object database. It compares nonzero expected old reference IDs before applying reference operations.
4. The server emits a status report. The loopback fixture verifies the pushed commit, tree, blob and final reference in the server database.

This custom bundle includes an index alongside its pack, unlike native Git wire transfer. The push method does not use sideband framing; the fetch direction does use channel-1 chunks containing the custom bundle. The tests do not establish external Git process interoperability, SSH/HTTP/TCP connections, full capability negotiation, end-to-end atomic reference transactions or verification of every received checksum. Those are separate engineering and acceptance requirements, not completed transport features.
