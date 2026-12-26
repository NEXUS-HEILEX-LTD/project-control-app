# Project Control explicit provider export v1

This is the repository-local, passive interchange contract accepted by
`CodexExplicitExportAdapter` and `ClaudeExplicitExportAdapter`. It is not a
claim that either provider's undocumented native store has this shape. An
exporter must deliberately produce this envelope without modifying its source.

The schema version is provider-specific:

- `project-control.codex-export.v1`
- `project-control.claude-export.v1`

Unknown optional JSON fields are allowed. A new required capability or a new
major schema version requires a new Project Control parser.

```json
{
  "schemaVersion": "project-control.codex-export.v1",
  "provider": "codex",
  "export": {
    "id": "export-stable-id",
    "createdAt": "2026-08-27T17:00:00Z",
    "coverage": "complete",
    "truncated": false,
    "recordCount": 1,
    "cursor": "opaque-provider-cursor",
    "authorization": "active"
  },
  "capabilities": [
    {
      "name": "sessions",
      "version": 1,
      "access": "granted",
      "required": true
    }
  ],
  "records": [
    {
      "id": "provider-event-id",
      "type": "session",
      "taskID": "provider-task-id",
      "sessionID": "provider-session-id",
      "workspace": {
        "path": "/user-selected/workspace",
        "gitCommonDirectory": "/user-selected/workspace/.git",
        "repositoryFingerprint": "stable-repository-fingerprint"
      },
      "observedAt": "2026-08-27T16:58:00Z",
      "effectiveAt": "2026-08-27T16:57:00Z",
      "revision": "full-git-revision",
      "dirtyFingerprint": "exact-dirty-state-fingerprint",
      "activity": "active",
      "deliveryStage": "working_mvp",
      "gate": {
        "status": "no_go",
        "ownerControlled": false
      },
      "blocker": "technical",
      "sessionLifecycle": "running",
      "nextAction": "Review the current test evidence.",
      "evidence": [
        {
          "id": "provider-evidence-id",
          "kind": "test",
          "summary": "Focused tests passed",
          "revision": "full-git-revision",
          "dirtyFingerprint": "exact-dirty-state-fingerprint",
          "observedAt": "2026-08-27T16:56:00Z"
        }
      ]
    }
  ]
}
```

## Closed vocabularies

- `coverage`: `complete`, `partial`, or `failed`.
- `authorization`: `active`, `logged_out`, `revoked`,
  `partial_permissions`, `provider_unavailable`, or `unknown`.
- capability `name`: `tasks`, `sessions`, `workspaces`, `evidence`, or
  `transcripts`.
- capability `access`: `granted`, `partial`, `denied`, or `unavailable`.
- record `type`: `task` or `session`.
- state claims use the raw values documented by the Project Control domain
  enums. Unknown claims are skipped and make coverage partial.

Provider-native task, session, record, and evidence identifiers are hashed
before leaving the adapter. Workspace paths exist only as in-memory identity
claims for the encrypted ingestion layer.

## Coverage and failure rules

`complete` is retained only when authorization is active, the exporter reports
complete non-truncated coverage, declared counts match, required capabilities
are supported, and every required record is processed within configured
limits. Any skipped/truncated/unknown required material downgrades the scan to
partial. Failed authorization, an exporter-declared failure, provider mismatch,
or unsupported required schema/capability emits no observations or evidence.

Duplicate record/evidence IDs with identical normalized content are idempotent.
The same ID with different normalized content is a collision and neither
version overwrites prior history.

Provider `release_ready` claims are normalized to `release_candidate`.
Provider claims can never clear an owner-controlled gate. More generally, only
the owner relaxes a gate: a `gate` claim with any status other than `no_go` is
not applied unless it opens an owner decision (`ownerControlled: true`), and a
warning `gate_relaxation_not_applied` is recorded. A provider may report a
no-go; clearing it takes an owner decision in Project Control.

A record binds only to a workspace that Local Git already discovered, matched by
its exact `path` and `gitCommonDirectory`. An export never creates or changes a
workspace or project identity; a record that names anything else is left
unbound and makes coverage partial. Evidence of kind `git_state` (Local Git's to
observe), `release_gate` (owner authority), `agent_loop`, or `manual` is refused.

The `dirtyFingerprint` is the value Project Control reports for the checkout (for
example in a handoff package); it covers the content of changed and untracked
files, so a producer should echo it rather than compute its own.

## Transcript boundary

The keys `prompt`, `response`, and `transcript` are detected but never decoded,
returned, logged, or persisted by this adapter. Declaring the `transcripts`
capability does not opt the app into raw-content storage; v1 always discards it.

## Resource bounds

The default limits are 25 MiB, 64 levels of JSON nesting, 10,000 records,
50,000 evidence items, and 250 sanitized warnings. The file reader rejects
symbolic links and non-regular files and checks the byte bound both before and
after reading.

## Built-in session-metadata exporter

`ProviderSessionMetadataExporter` produces this envelope from a local Codex
home or `sessions` folder (rollout `*.jsonl` files) or a Claude Code home or
`projects` folder (root `*/*.jsonl` transcripts) that the owner selects in
Sources & Privacy. It is metadata-only:

- each file is opened without following symbolic links and read in two bounded
  windows (head 1 MiB, tail 256 KiB) to find the native session ID, working
  directory, and newest event time; prompt, response, tool, summary, and
  instruction text is never copied into the envelope;
- Codex subagent threads and Claude `subagents/` transcripts are skipped as
  children of a root session;
- a session is exported only when its working directory lies inside a
  workspace the owner already approved for discovery, and the record carries
  that workspace's path, Git common directory, and repository fingerprint so the
  ingestion planner binds it without running Git; other sessions are counted
  and skipped;
- records are `session` records with `sessionLifecycle: unknown` (metadata
  shows that a session exists and when it last changed, not whether it is
  live), with IDs of the form `<session>@<last activity>` so an unchanged
  folder re-exports identically and new activity becomes a new record;
- unreadable files or a truncated listing (default 5,000 newest files, 50,000
  directory entries, depth 6) make coverage `partial`.

The exporter never modifies the selected folder. Its tests use synthetic
fixtures only; they are shaped like the files that both tools write, and are not
provider-issued fixtures.

Conversations run inside Project Control are recorded separately as
`project-control-conversations` session observations (local-observation trust)
when a run starts, finishes, or is left uncertain by shutdown, keyed by Project
Control's own conversation ID rather than the provider's session ID.
