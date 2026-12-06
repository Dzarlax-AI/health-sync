# Sleep candidate contract rehearsal

The Swift fixture uses the production encoder. Run the fixture and the server's existing ingest and rollback checks against a disposable PostgreSQL cluster on a Unix socket.

```sh
READINESS_TEST_DSN='postgresql://postgres@/postgres?host=/path/to/disposable/socket&port=55437' \
  bash contract-tests/sleep-candidates/run.sh /path/to/server/worktree core
```

Use `core` with the server sleep projection branch. It checks the Swift-to-server contract, XML provenance and snapshot time, revision ordering, confirmed withdrawals, and rollback. Use `early` with the stacked EnergyBank pilot branch to include early observation and shadow replay checks. Either mode fails if a required test did not run. The optional `legacy` mode rehearses the pre-revision contract on the clean release tree from server PR #280.

## Delivery from the app

Every installation sends `sleep_candidates_v1` when sleep sync is on. There is no managed app configuration and no Debug pilot file. The server decides per profile: with the feature or the rollout mode off it takes the ordinary path and returns no candidate ACK; in `prepare` or `serve` it stores the packet and returns the ACK. Only the server decides whether candidates affect results.

- **Writer identity.** The journal is partitioned by the endpoint and the credential fingerprint, so packets never move to another server account. A device-only Keychain marker (`health-sync.sleep-writer.<partition>`) holds the enrollment UUID. It survives a reinstall, so a lost journal is recreated for the same enrollment. A recreated journal, and a new credential for an endpoint that already has a journal (key rotation; one phone has one account), start at a history floor and never resend older nights.
- **Flags.** Revision-bound coverage and anchored deletion evidence are on. Early observations are off. Eligible sources are device-bound ones (bundle and HealthKit device identifier) and first-party Apple Health bundles (`com.apple.health.<UUID>`, written by Apple Watch and iPhone, one bundle per device, no device identifier). The latter keep the managed pilot's bundle-only ID, `hk-source-v1-` + digest(bundle), so nights the pilot already delivered are repeats, not duplicates. Because that ID does not show the device binding, the journal records which bundle-only IDs belong to first-party bundles and treats them as device-bound for revisions, deletion evidence and withdrawals. Third-party bundles without a device identifier are not sent.
- **Stable candidate IDs.** A new night's candidate ID is derived from its source and its HealthKit sample IDs. A recreated journal sends the same ID and revision again. The server answers a byte-identical repeat as a repeat and a changed copy with HTTP 409; it never stores a second candidate for the same night.
- **History floor.** Nights whose noon-to-noon window starts before 2026-11-21T00:00Z are not sent. The managed pilot already delivered history through the night ending 2026-11-21. After an update the app sends every night since then in its one-time history read, which reaches back to the floor (at least 30, at most 90 days, including nights older than the 14-day deletion window), and later nights from ordinary syncs.
- **No ACK, 401 or 403.** The packet stays at the head of the queue and is retried once per UTC day (the confirmation rotates daily).
- **Explicit refusals (HTTP 400, 409, 413, 422).** A multi-night packet is split into single nights; a refused single night is skipped and never resent. Later packets are not blocked.
- **Any other HTTP status (404, 408, 429, 5xx, ...) and network errors.** The packet is kept and retried with exponential backoff (1 minute up to 6 hours), honoring `Retry-After`.
- **Queue bound.** Above 96 packets the oldest new-night packets and early observations are dropped; their nights leave the journal and the next history read derives them again with the same candidate ID. Revisions are dropped only above 384 packets. Withdrawals are never dropped.
- **Deletion window.** The 14-day window bounds only revisions and withdrawals of known nights. A night the journal has never seen is sent whatever its age, so a resync after a long outage delivers every missed night.
- Ordinary sync never waits for candidate delivery. It runs after the legacy checkpoint is saved.

The file-protected journal contains opaque source IDs, local source names, sample identifiers, interval times and sleep stages, anchor and deletion evidence, and the pending packet bytes. Review counts and delivery holds are logged in the `sleep-candidates` log category.

A revision needs a completed local noon-to-noon window in the episode's recorded time zone, including both windows for a date correction. Loss of an interval requires evidence of a replacement. A complete read with no evidence for a previous night records it for review.

## Before a pilot or reader rollout

Check real HealthKit permissions, metadata, source stability, Watch and RingConn samples, the managed configuration handoff, and background recovery on the authorized iPhone. Measure packet size, time to ACK, queue age and time to a prepared result. Routing to `serve` also requires server-side suitability and main-session selection, revocation and atomic episode replacement, and proof of convergence across arrival orders for ordinary and candidate writes. Review the agreed history range for every active profile before switching readers.
