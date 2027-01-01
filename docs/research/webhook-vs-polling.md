# Research: Local GitHub Webhook vs. Smart Polling Options for Foundry

- **Issue:** `andyhorn/foundry#18` (Map: `#17` — *Automate ticket triage and pick-up*)
- **Scope:** Single-repository event delivery (issues, labels, comments) to a local Foundry Dart CLI/TUI process running alongside LM Studio.
- **Primary sources:** Official GitHub REST/GraphQL/Webhook/Actions docs, GitHub CLI (`gh`) & `cli/gh-webhook` docs, `probot/smee.io` README, Cloudflare Tunnel docs, Tailscale Funnel docs, and the Foundry repository (`lib/src/github/github_client.dart`, `lib/src/engine/run_scheduler.dart`, `pubspec.yaml`).

---

## Executive Summary & Recommendation

**Recommendation: Use Smart REST Conditional Polling as the default and primary event source**, with **`gh webhook forward` offered only as an optional, opt-in low-latency accelerator** (always backed by a startup/wake catch-up poll).

Why Smart REST Conditional Polling wins for Foundry:

1. **Laptop-sleep & offline recovery is built in:** GitHub does **not** automatically retry failed webhook deliveries ([GitHub Webhooks Best Practices / Redelivery docs](https://docs.github.com/en/webhooks/using-webhooks/handling-failed-webhook-deliveries)). Any webhook-only design (`gh webhook forward`, `smee.io`, Cloudflare Tunnel, Tailscale Funnel) silently misses events while a laptop is asleep or Foundry isn't running, which means Foundry would need a catch-up poll anyway.
2. **Zero extra infrastructure or public attack surface:** Polling uses Foundry's existing `gh` auth session (no public URL, no DNS, no daemon, no `admin:repo_hook` scope, no tunnel binary, no webhook secret rotation).
3. **Near-zero rate-limit cost:** GitHub REST conditional requests (`ETag` + `If-None-Match`) returning `304 Not Modified` **do not count against your primary 5,000 req/hr quota** ([GitHub REST API Best Practices](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api)).
4. **Native fit with Foundry's stack:** Foundry already depends on `http: ^1.2.2` (`pubspec.yaml`) and authenticates via `gh` (`lib/src/github/github_client.dart`). Adding conditional `GET /repos/{owner}/{repo}/issues` and `GET /repos/{owner}/{repo}/issues/comments` requests with `since` + `ETag` requires minimal code and zero external dependencies.

> **Important caveat on GitHub's Events API:** Do **not** rely solely on `GET /repos/{owner}/{repo}/events` for issue triage/pick-up. Official GitHub documentation notes that it is capped at **300 events / past 30 days** and is **not built for real-time use cases** — latency can range from **30 seconds to 6 hours** ([GitHub Events API docs](https://docs.github.com/en/rest/activity/events)). Poll the Issues and Issue Comments endpoints directly instead.

---

## Foundry Architecture Context

From the local repository:

- **Runtime:** Dart `^3.11.0` CLI & TUI (`dart_tui`), local single-user process running alongside LM Studio (`http://localhost:1234/v1`).
- **Existing dependencies (`pubspec.yaml`):** `args`, `dart_tui`, `http: ^1.2.2`, `path`, `yaml`.
- **GitHub integration (`lib/src/github/github_client.dart`):**
  - Abstract `GitHubClient` interface implemented by `GhCliGitHubClient` (shells out via `Process.run('gh', args)`).
  - Currently supports `listIssues`, `getIssue`, `commentOnIssue`, `addLabelsToIssue`, `createIssue`, `updateIssue`, `closeIssue`, `deleteIssue`, PR CRUD/merge.
  - Does not yet expose issue comments listing, webhook HTTP listener, or ETag caching.
- **Scheduler (`lib/src/engine/run_scheduler.dart`):**
  - Persists queued/running runs locally via `RunStore` and deduplicates by issue number (`isIssueActiveOrQueued`).
  - Stops runs at `Awaiting Human Approval` (map `#17`).
- **Triage vocabulary (`docs/agents/triage-labels.md`):** `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`.
- **Auth advantage:** `gh auth token` prints the active authenticated token for `github.com` ([`gh auth token` manual](https://cli.github.com/manual/gh_auth_token)), and `gh api -i` / `--include` returns raw HTTP status lines and headers including `ETag`, `X-RateLimit-*`, and `Retry-After` ([`gh api` manual](https://cli.github.com/manual/gh_api)).

---

## Detailed Option Evaluation

### 1. `gh webhook forward` (GitHub CLI extension: `cli/gh-webhook`)

- **How it works:** Official `gh` extension (`gh extension install cli/gh-webhook`). Registers a temporary webhook on the repo/org via the GitHub API, opens an outbound WebSocket bridge to GitHub infrastructure, and forwards incoming webhook payloads to a local HTTP endpoint (`http://localhost:<port>/webhook`). On `Ctrl+C`, it attempts to delete the temporary webhook ([`cli/gh-webhook`](https://github.com/cli/gh-webhook)).
- **Setup complexity:** **Low–Medium.** Requires installing the extension (`gh extension install cli/gh-webhook`), managing a child process lifecycle inside Foundry, and running a local `dart:io` `HttpServer` to receive payloads.
- **Security / auth requirements:**
  - Outbound-only connection (no public IP or inbound firewall ports).
  - Optional `--secret` flag validates `X-Hub-Signature-256` (HMAC-SHA256).
  - Requires webhook management permissions (`admin:repo_hook` or `repo` scope for repo hooks; `admin:org_hook` via `gh auth refresh --scopes admin:org_hook` for org hooks).
- **Laptop-sleep / offline recovery:** **Poor.** GitHub does not automatically retry failed webhook deliveries; manual or API redelivery is only possible for deliveries within the **past 3 days** ([GitHub Webhooks docs](https://docs.github.com/en/webhooks/using-webhooks/handling-failed-webhook-deliveries)). Also, if the laptop sleeps or Foundry crashes hard (`SIGKILL`), the temporary webhook can be left dangling until cleaned up.
- **Event latency:** **Low (sub-second to ~2s)** while connected.
- **GitHub API rate limits:** **Minimal.** Webhook deliveries themselves do not consume REST/GraphQL quota.
- **Self-event filtering:** Easy using webhook payload fields (`sender.login`, `comment.body` marker/footer, `label.name`), plus `X-GitHub-Delivery` for idempotent deduplication.
- **Fit with Foundry:** Good *secondary* option because it stays in the `gh` ecosystem, but Foundry still needs a local `HttpServer`, child-process supervision, orphan-hook cleanup, and a catch-up poll on startup/wake.

---

### 2. `smee.io` / `smee-client` Relay

- **How it works:** GitHub sends webhooks to a unique public `https://smee.io/<channel>` URL. The service streams payloads over Server-Sent Events (SSE) to a local `smee-client` (or custom SSE client) which forwards them to `localhost` ([`probot/smee.io`](https://github.com/probot/smee.io)).
- **Setup complexity:** **Low–Medium.** Requires creating a channel URL, configuring a persistent repo webhook in GitHub settings, and running `smee-client` (Node/npm) or implementing an SSE consumer in Dart.
- **Security / auth requirements:**
  - **Explicitly development-only:** The `probot/smee.io` README warns that Smee is for local development/testing only, not production.
  - **Unauthenticated channels:** Anyone who knows/guesses the channel URL can view incoming payloads in the browser UI. The README explicitly warns **never** to send sensitive data or secrets through public Smee channels.
  - Still requires HMAC verification of `X-Hub-Signature-256` with a webhook secret.
- **Laptop-sleep / offline recovery:** **Poor.** `smee.io` does **not** persist payloads on the server side — it is a stateless SSE pass-through (the web UI only caches seen payloads in browser `localStorage`). Any event sent while `smee-client` is offline is permanently dropped from the stream.
- **Event latency:** **Low (~1–2s)** while connected.
- **GitHub API rate limits:** **Minimal** for delivery; requires webhook secret management.
- **Self-event filtering:** Same as webhooks (`sender.login`, marker, `X-GitHub-Delivery`).
- **Fit with Foundry:** **Weak.** Introduces a third-party unauthenticated relay and an extra Node/CLI dependency for private or single-developer repos without solving offline recovery.

---

### 3. Self-Hosted Tunnels (Cloudflare Tunnel / Tailscale Funnel)

#### 3a. Cloudflare Tunnel (`cloudflared`)
- **How it works:** Outbound-only daemon to Cloudflare's edge exposing a local HTTP port. Two modes ([Cloudflare Tunnel docs](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)):
  - **Quick Tunnels (`*.trycloudflare.com`):** Free, no account/domain needed, ephemeral URL that changes on every restart, capped at 200 in-flight requests, no SSE, no uptime SLA.
  - **Named Tunnels:** Free tier supported, stable custom domain via `config.yml` + Cloudflare account, TLS/DDoS/WAF protection.
- **Setup complexity:** **Medium (Quick) / High (Named).** Installing `cloudflared`, maintaining a Cloudflare account + domain (for Named Tunnels — Quick Tunnels are unusable for persistent GitHub webhooks because the URL changes every restart), configuring GitHub repo webhooks + secrets.

#### 3b. Tailscale Funnel
- **How it works:** Routes public HTTPS traffic from `<machine>.<tailnet>.ts.net` through Tailscale's relay servers to a local port with automatic Let's Encrypt TLS certificates. Available on the free Personal plan ([Tailscale Funnel docs](https://tailscale.com/kb/1223/funnel)).
- **Limitations:** Only public TCP ports **`443`, `8443`, `10000`** are allowed (paths differentiate services via `--set-path`). Requires MagicDNS + HTTPS certs enabled on the tailnet. Subject to non-configurable relay bandwidth limits.
- **Setup complexity:** **Medium** if the developer already uses Tailscale; **High** otherwise.

#### Common Evaluation (Cloudflare Tunnel & Tailscale Funnel)
- **Security / auth requirements:** Outbound-only (no router port forwarding), automatic HTTPS, **but** exposes an HTTP endpoint to the public internet. Must strictly verify `X-Hub-Signature-256` and respond `2XX` within **10 seconds** or GitHub terminates the delivery ([GitHub Webhooks Best Practices](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks)).
- **Laptop-sleep / offline recovery:** **Poor.** Same GitHub rule: **no automatic retries**; missed deliveries require manual/API redelivery within 3 days or a catch-up poll.
- **Event latency:** **Low (sub-second to ~2s)** while awake and reachable.
- **GitHub API rate limits:** **Minimal** for delivery.
- **Self-event filtering:** Same as webhooks.
- **Fit with Foundry:** **Overkill** for a single-developer local CLI/TUI tool. Adds public internet exposure, external accounts/daemons, and still requires a catch-up poll on wake.

---

### 4. GitHub Actions Dispatch / Artifact / Queue Patterns

- **How it works:** A GitHub Actions workflow triggers on `issues` (`opened`, `edited`, `labeled`, `unlabeled`, `reopened`) and `issue_comment` (`created`, `edited`), writes event payloads to a queue (e.g., uploading an artifact, committing to a branch/orphan ref, or triggering `repository_dispatch`). Foundry polls Actions artifacts/runs (or fetches the branch) to consume queued events ([GitHub Actions `events that trigger workflows`](https://docs.github.com/en/actions/using-workflows/events-that-trigger-workflows), [`repository_dispatch`](https://docs.github.com/en/rest/repos/repos#create-a-repository-dispatch-event)).
- **Setup complexity:** **High.** Requires committing `.github/workflows/*.yml` to the target repo, managing artifact naming/cleanup or a queue branch, and handling permissions.
- **Security / auth requirements:** Runs inside GitHub's runner environment using `GITHUB_TOKEN`. No public local endpoint needed. Note: `workflow_dispatch` / `repository_dispatch` triggered with `GITHUB_TOKEN` will still create workflow runs, so loop prevention is critical.
- **Laptop-sleep / offline recovery:** **Strong (if persisted in artifacts/branch).** Events stay queued while the laptop sleeps, governed by artifact/log retention (default/max **90 days** for public repos; customizable **1–400 days** for private repos) ([GitHub Actions retention docs](https://docs.github.com/en/actions/learn-github-actions/usage-limits-billing-and-administration)).
- **Event latency:** **Medium–High (10–60s+)** due to runner spin-up + polling interval to fetch artifacts.
- **GitHub API rate limits & billing:** Consumes **Actions compute minutes** (rounded up to the nearest minute per job on private repos; free on public repos) and **artifact storage** billing if unpruned. Foundry still has to poll the REST API to discover and download new artifacts.
- **Self-event filtering:** Can filter in workflow `if:` conditions (`github.actor`, event markers) AND locally in Foundry.
- **Fit with Foundry:** **Weak.** Invasive (requires workflow files in the target repo), slower, burns private-repo Actions minutes, and ironically still requires Foundry to poll GitHub to pull queued events.

---

### 5. Smart Polling (REST Conditional Requests, `since`, Adaptive Backoff, & GraphQL)

#### 5a. REST API Conditional Requests (`ETag` / `If-None-Match` + `since`)
- **How it works:** Foundry uses `package:http` (already in `pubspec.yaml`) with the bearer token from `gh auth token` (or `gh api -i`) to poll:
  - `GET /repos/{owner}/{repo}/issues?state=open&sort=updated&direction=desc&since=<watermark>` ([List repository issues](https://docs.github.com/en/rest/issues/issues#list-repository-issues))
  - `GET /repos/{owner}/{repo}/issues/comments?sort=updated&direction=desc&since=<watermark>` ([List issue comments for a repository](https://docs.github.com/en/rest/issues/comments#list-issue-comments-for-a-repository))
  - *(Optional)* `GET /repos/{owner}/{repo}/issues/events` for explicit label event history if full audit trails are needed.
  - On each subsequent request, send `If-None-Match: <last-etag>`. When unchanged, GitHub returns **`304 Not Modified`** with an empty body.
- **Note on `GET /repos/{owner}/{repo}/events`:** Supports `ETag` + `X-Poll-Interval`, **but** GitHub explicitly warns it holds only the last **300 events / 30 days** and is **not real-time (30s to 6h latency)** ([GitHub Events API](https://docs.github.com/en/rest/activity/events)). Use the Issues and Issue Comments endpoints instead.

#### 5b. Why REST beats GraphQL for Polling
- GitHub's **GraphQL API** uses a **point-based rate limit** (5,000 points/hour for users/PATs), calculated per query based on node counts and nesting ([GraphQL rate limits](https://docs.github.com/en/graphql/overview/rate-limits-and-query-limits-for-the-graphql-api)).
- **GraphQL does NOT support HTTP `ETag` / `If-None-Match` / `304 Not Modified`.** Because queries are `POST` requests with custom bodies, every poll consumes points even when nothing changed.
- Therefore, **use REST conditional polling for change detection**, and only use `gh`/GraphQL/full fetches when a change is actually detected.

#### Evaluation
- **Setup complexity:** **Very Low.** Zero external binaries, zero repo changes, zero GitHub webhook config. Works immediately with `gh auth`.
- **Security / auth requirements:** **Best-in-class.** Outbound HTTPS only, zero public attack surface, no webhook secrets, no `admin:repo_hook` scope — uses the same read/write repo token `gh` already has.
- **Laptop-sleep / offline recovery:** **Excellent.** Persist `lastWatermark` (ISO 8601 `updated_at` timestamp, minus a small overlap window like 5s for clock skew) and ETags in `.foundry/`. On startup or wake from sleep, the very first poll fetches *every* issue/comment updated while offline, with zero dropped events and no 3-day window limit.
- **Event latency:** **Low–Medium (configurable; e.g., 15–30s active, 60–120s idle with adaptive backoff).** Respect `Retry-After` and `x-ratelimit-reset` headers on `403`/`429` ([REST Rate Limits](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)).
- **GitHub API rate limits:** **Negligible.**
  - Primary limit: **5,000 requests/hour** (authenticated user/PAT).
  - Conditional `304 Not Modified` responses cost **0 primary rate limit points**.
  - Even if every poll returned `200 OK`, 2 endpoints every 30s = 240 req/hr (**4.8%** of quota). With `304` + adaptive backoff, real usage is typically < 10–30 req/hr.
  - Secondary rate limits: run poll requests **serially** (not parallel bursts) and pace mutations (`POST`/`PATCH`) by ≥ 1s as recommended by GitHub.
- **Self-event filtering:** **Critical — must be designed explicitly** (see below).
- **Fit with Foundry:** **Ideal.** Directly reuses `http: ^1.2.2`, `gh auth token` (or `gh api -i`), and `RunScheduler`'s existing deduplication. Easy to mock in tests via `GitHubClient` / fake HTTP client.

---

## Self-Event Filtering (Loop Prevention)

Because Foundry runs as a single developer using their own `gh` token (not a separate GitHub App bot account), **filtering solely by `sender.login` / `author.login` will ignore legitimate human edits/comments from the same user!**

Recommended defense-in-depth for **both** polling and webhooks:

1. **Embedded HTML marker in Foundry-authored comments:** Append an invisible marker such as `<!-- foundry:auto v1 run=<id> -->` to every automated comment Foundry posts. Skip any comment containing that marker.
2. **Self-mutation ledger (local state):** Record `(issueNumber, action, label/commentHash, timestamp)` in `.foundry/` whenever Foundry executes `addLabelsToIssue`, `updateIssue`, or `commentOnIssue`. Suppress matching state transitions observed within a short TTL / matching content hash.
3. **Declarative state-machine guards:** Only act on *transitions* that require work (e.g., an issue newly lacking any triage label, or explicitly holding `ready-for-agent` with no active/queued/completed run for its current body hash).
4. **Idempotent deduplication:**
   - For polling: deduplicate on `(issueNumber, updatedAt)` and `(commentId, updatedAt)` plus a body content hash.
   - For webhooks: deduplicate on `X-GitHub-Delivery`.

---

## Comparison Matrix

| Option | Setup Complexity | Security / Public Exposure | Offline / Sleep Recovery | Event Latency | API Rate Limits / Cost | Self-Event Filtering | Fit w/ Foundry (`Dart` + `gh`) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **Smart REST Polling (`ETag` + `since`)** | **Very Low** (zero extra setup) | **Best** (outbound only, existing `gh` scope) | **Excellent** (persisted watermark catches up fully) | 15–60s (adaptive) | `304` = **0 quota**; <5% even when busy | Marker + local mutation ledger + content hash | **Best** (uses `http` + `gh auth token`) |
| **GraphQL Polling** | Low | Best (outbound only) | Excellent | 15–60s (adaptive) | **Costs points every poll** (no ETag/304) | Same as REST | Good, but worse quota than REST |
| **`gh webhook forward`** | Low–Medium (extension + child proc + local HTTP) | Good (outbound WS, needs hook scope + secret) | **Poor** (no auto-retry; 3-day manual redelivery) | **~1–2s** | Minimal delivery cost | Marker + ledger + `X-GitHub-Delivery` | Good *optional accelerator* |
| **`smee.io` / `smee-client`** | Low–Medium (extra Node client + repo hook) | **Weak** (unauthenticated public channel; dev-only) | **Poor** (stateless; misses events when offline) | ~1–2s | Minimal delivery cost | Same as webhooks | Weak |
| **Cloudflare Tunnel** | Medium (Quick: ephemeral URL) / High (Named: account + domain) | Public endpoint (requires HTTPS + HMAC) | **Poor** (no auto-retry) | ~1–2s | Minimal delivery cost (Free tier) | Same as webhooks | Overkill |
| **Tailscale Funnel** | Medium (if on Tailscale) / High | Public endpoint (ports 443/8443/10000; HTTPS + HMAC) | **Poor** (no auto-retry) | ~1–2s | Minimal delivery cost (relay caps) | Same as webhooks | Overkill |
| **GitHub Actions Queue/Artifacts** | High (workflow YAML in target repo) | Good (no public endpoint) | **Strong** (90d public / 1–400d private retention) | 10–60s+ (runner + poll) | Burns Actions min (private) & storage | Workflow `if:` + marker | Weak (still needs polling) |

---

## Concrete Design Notes for Map #17

1. **Primary mechanism:** Add a lightweight REST conditional poller in Foundry backed by `package:http` + `gh auth token` (fallback to `gh api -i` if desired):
   - Track per-endpoint `{ etag, lastWatermark }` in `.foundry/`.
   - Poll `issues?state=open&sort=updated&direction=desc&since=...` and `issues/comments?sort=updated&direction=desc&since=...` **serially**.
   - Use adaptive backoff (e.g., 15–20s when active/unsettled, backing off to 60–120s when idle with repeated `304`s; immediate poll on TUI `R` refresh and on startup).
   - Always honor `Retry-After` and `x-ratelimit-reset` on `403`/`429`.
2. **Optional future accelerator:** Keep an internal `EventSource` interface so an optional `gh webhook forward` adapter can be plugged in later for ~1–2s latency **while still relying on the poller for startup/wake catch-up**.
3. **Out of scope to double-check in follow-up tickets:**
   - Exact `foundry.yaml` config schema (`automation.poll_interval_seconds`, `automation.enabled`, etc.).
   - Whether Foundry polls **only** while TUI/daemon is open vs. a dedicated `foundry watch` subcommand.
