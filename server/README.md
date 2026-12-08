# Lang Coach Cloud

An authenticated, budget-capped LLM proxy for the Lang Coach apps. The server holds the
provider API key. With open sign-up on, any copy of the app registers for a free device
token with a small allowance; invited people redeem an invite code for larger caps. Every
request is metered against hard per-user and global spend caps.

**Design goal: total spend is hard-bounded even if a token leaks or a client misbehaves.**

- The client never chooses the model, the output-token ceiling, or the price. It sends a
  `tier` (`chat` | `quick`); everything else is server configuration.
- Every request reserves its worst-case cost against the user's day, the user's month, and
  the global month in one transaction before the provider is called, then settles to the
  actual cost afterwards. Concurrent requests cannot overshoot a cap.
- Counters always include outstanding reservations, so a crash mid-request over-counts
  rather than under-counts.

> **Model ids and prices go stale.** The defaults in `src/langcoach_server/config.py`
> (`DEFAULT_MODELS`, `DEFAULT_PRICES`) were correct when written. Before deploying, check
> them against the provider's pricing page and override with `LANGCOACH_CHAT_MODEL`,
> `LANGCOACH_QUICK_MODEL` and `LANGCOACH_PRICES`. A wrong price means the ledger (and so
> the caps) are off by the same factor. The server refuses to start if a configured model
> has no price.

## Layout

```
src/langcoach_server/
  app.py         FastAPI app factory, routes, error envelope, body limit, JSON logs
  config.py      Settings (env, prefix LANGCOACH_), default models and prices
  models.py      Domain dataclasses and the HTTP schema
  budget.py      Pure spend arithmetic: prices, estimates, cap check, UTC periods
  providers.py   Gemini / Anthropic / OpenAI adapters behind the Provider protocol
  security.py    Invite codes, device tokens, client-IP extraction
  admin.py       langcoach-admin CLI
  store/         Store protocol, SQLiteStore, FirestoreStore
tests/           pytest suite (upstream HTTP mocked; no network)
```

## Local development

```bash
uv sync --extra gcp                      # the gcp extra is only needed for Firestore
uv run pytest
uv run ruff check && uv run ruff format --check
uv run mypy

export LANGCOACH_API_KEY=...             # provider key; or put it in ./.env
uv run langcoach-admin create-invite --label me
uv run uvicorn langcoach_server.app:create_app --factory --reload --port 8080

curl -s localhost:8080/v1/auth/redeem -H 'content-type: application/json' \
  -d '{"invite_code": "XXXX-XXXX-XXXX-XXXX", "device_name": "curl"}'
curl -s localhost:8080/v1/chat -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"tier": "quick", "system": "", "messages": [{"role": "user", "content": "안녕"}], "temperature": null}'
```

Local runs use SQLite (`./langcoach.db`). The test suite runs every store and API test
against SQLite and against `FirestoreStore` backed by an in-memory fake client. To run it
against the real Firestore emulator as well:

```bash
gcloud emulators firestore start --host-port=127.0.0.1:8791 &
FIRESTORE_EMULATOR_HOST=127.0.0.1:8791 uv run pytest
```

## HTTP API

Errors are always `{"error": {"code": "...", "message": "..."}}`; `message` is safe to show
to the user.

| Endpoint | Success | Errors |
| --- | --- | --- |
| `GET /healthz`, `GET /health` | `{"ok": true}` | Cloud Run's front end swallows `/healthz` (it reserves paths ending in `z`); use `/health` there |
| `POST /v1/auth/register` `{device_name}` | `{token, label: "Free"}` (token shown once) | `403 signup_closed`, `429 rate_limited` |
| `POST /v1/auth/redeem` `{invite_code, device_name}` | `{token, label}` (token shown once) | `404 invalid_invite`, `403 invite_revoked`, `409 device_limit`, `429 rate_limited` |
| `GET /v1/me` (Bearer) | `{label, daily, monthly, models}` | `401 invalid_token` |
| `DELETE /v1/me` (Bearer) | `204`: deletes this device's token and device name (the app's *Turn off*); spend totals stay for the caps | `401 invalid_token` |
| `POST /v1/chat` (Bearer) `{tier, system, messages, temperature}` | `{text, usage, budget}` | `401 invalid_token`, `413 request_too_large`, `422 invalid_request`, `429 rate_limited` (+`Retry-After`), `429 budget_exceeded` (+`resets_at`), `502 upstream_error`, `503 service_paused`, `504 upstream_timeout` |

`resets_at` is always UTC, formatted `YYYY-MM-DDTHH:MM:SSZ`. Unknown request fields
(including `model`) are ignored.

## Configuration

All settings are environment variables with the prefix `LANGCOACH_` (a local `.env` is also
read).

| Variable | Default | Notes |
| --- | --- | --- |
| `PROVIDER` | `gemini` | `gemini` \| `anthropic` \| `openai` |
| `API_KEY` | | Provider key. Required to serve; not needed by the admin CLI |
| `CHAT_MODEL` / `QUICK_MODEL` | per provider | gemini: `gemini-3.8-flash` / `gemini-3.5-flash-lite` |
| `PRICES` | `{}` | JSON merged over the defaults: `{"model": {"input": 0.30, "output": 2.50}}`, USD per 1M tokens |
| `MAX_OUTPUT_TOKENS_CHAT` / `_QUICK` | `1024` / `2048` | Always sent to the provider |
| `MAX_INPUT_CHARS` | `60000` | `system` + all message contents |
| `MAX_MESSAGES` | `80` | |
| `MAX_BODY_BYTES` | `1000000` | Rejected before parsing |
| `DAILY_USD` / `MONTHLY_USD` | `0.50` / `5.00` | Per-user defaults; overridable per invite |
| `GLOBAL_MONTHLY_USD` | `80.00` | Across all users |
| `REQUESTS_PER_MINUTE` | `20` | Per user, fixed window, stored in the store |
| `REDEEM_PER_HOUR` | `10` | Per client IP |
| `MAX_DEVICES` | `4` | Default tokens per invite |
| `OPEN_SIGNUP` | `false` | `true` lets any app register (`/v1/auth/register`) |
| `OPEN_DAILY_USD` / `OPEN_MONTHLY_USD` | `1.00` / `30.00` | Per sign-up; changes apply to existing sign-ups |
| `SIGNUP_PER_HOUR` | `3` | Per client IP |
| `SIGNUPS_PER_DAY` | `200` | Across everyone; bounds allowance farming |
| `KILL_SWITCH` | `false` | `true` makes `/v1/chat` return `503 service_paused` |
| `CHARGE_UNKNOWN_OUTCOMES` | `true` | See "Failure accounting" |
| `REQUEST_TIMEOUT_SECONDS` | `60` | Upstream call |
| `TRUSTED_PROXY_HOPS` | `1` | See "Client IP" |
| `GEMINI_THINKING_BUDGET` | `0` | `none` omits the field |
| `GEMINI_THINKING_BUDGETS` | `{}` | JSON per-model overrides, merged over `DEFAULT_GEMINI_THINKING_BUDGETS` (flash-lite: omitted) |
| `ANTHROPIC_EFFORT` | `low` | `none` omits the field |
| `STORE` | `sqlite` | `sqlite` \| `firestore` |
| `SQLITE_PATH` | `langcoach.db` | |
| `FIRESTORE_PROJECT` / `FIRESTORE_DATABASE` | ADC project / `(default)` | |

Provider notes:

- **Gemini** bills thinking tokens as output and counts them against
  `maxOutputTokens`. Thinking is disabled by default (`thinkingBudget: 0`) so a 1024-token
  reply is not consumed by reasoning. Models that cannot disable thinking (Pro-class) need
  `LANGCOACH_GEMINI_THINKING_BUDGET=none` and a larger output ceiling. Checked live on
  2026-12-07: `gemini-3.5-flash-lite` rejects `thinkingBudget: 0` (400) but doesn't think
  without it, so the field is omitted for flash-lite by default
  (`DEFAULT_GEMINI_THINKING_BUDGETS`). `gemini-3.8-flash` accepts 0 yet still thinks on some
  prompts (hundreds of output tokens for a one-line reply), so budget its caps accordingly.
- **Anthropic** defaults to `claude-opus-5-5` (chat) and `claude-haiku-5-5` (quick);
  `claude-sonnet-5-5` is also in the price table as a cheaper chat option. `temperature` is
  not forwarded because current Claude models reject non-default sampling parameters. These
  models think by default and thinking counts against `max_tokens`, so `effort` is sent as
  `low`; raise `LANGCOACH_MAX_OUTPUT_TOKENS_*` if replies are cut short.
- **OpenAI** defaults to `gpt-6.1-terra` (chat) and `gpt-6-luna` (quick), uses
  `max_completion_tokens`, and does not forward `temperature` (gpt-5-era and later models
  reject non-default values).

## How spend is bounded

1. **Estimate.** Input tokens are estimated conservatively from characters: 1 token per 2
   ASCII characters, 2 tokens per non-ASCII character (Korean is token-dense), plus
   per-message overhead. Worst-case cost = estimated input x input price + the tier's
   `max_output_tokens` x output price.
2. **Reserve.** One transaction reads the user's day, the user's month and the global
   month, refuses if adding the worst case would exceed any cap, and otherwise writes the
   hold. Periods are UTC calendar days and months.
3. **Call** the provider with `max_output_tokens` set.
4. **Settle** to the cost computed from the provider's reported usage. If the provider
   reports no usage, the worst-case estimate is kept.

Because holds are worst-case, a user is cut off slightly before the cap rather than after
it. The only way actual spend can exceed a hold is if the provider counts more input tokens
than the estimate; that excess is still recorded at settlement, and it is bounded per
request by `MAX_INPUT_CHARS`.

### Failure accounting

| Outcome | Ledger |
| --- | --- |
| Provider returned an HTTP error, or the connection was never established | Hold released |
| Provider answered but with no text (blocked, refusal) and reported usage | Charged at reported usage |
| Read timeout, dropped connection, unreadable 200 | Charged at the worst-case estimate |
| Server crash or client disconnect mid-call | Hold stays in place |

The third row is deliberate: once the request has reached the provider it may be billed
even though no reply arrived, and releasing those holds would let a client that provokes
timeouts spend without being metered. Set `LANGCOACH_CHARGE_UNKNOWN_OUTCOMES=false` to
release them instead.

### Client IP

The redeem limiter keys on the caller's IP. Each trusted proxy appends the address it saw
to `X-Forwarded-For`, so with N trusted proxies the N-th entry from the right is the first
one the client cannot forge; entries to its left are client-supplied and ignored.

- Cloud Run on its `run.app` URL: `TRUSTED_PROXY_HOPS=1` (default).
- Behind an external HTTPS load balancer: `2`.
- No proxy: `0` (uses the socket peer).

IPv6 callers are bucketed by /64. Only a truncated SHA-256 of the IP is stored.

## Deploy to Cloud Run

```bash
export PROJECT=my-project REGION=us-central1
export SA=langcoach-run@$PROJECT.iam.gserviceaccount.com
gcloud config set project $PROJECT

gcloud services enable run.googleapis.com cloudbuild.googleapis.com \
  artifactregistry.googleapis.com secretmanager.googleapis.com firestore.googleapis.com

# Firestore in native mode, plus TTL cleanup for rate-limit counters. In a project that
# already uses Firestore, give Lang Coach its own named database (and add
# LANGCOACH_FIRESTORE_DATABASE=langcoach to the deploy's env vars below).
gcloud firestore databases create --database=langcoach --location=nam5 --type=firestore-native
gcloud firestore fields ttls update expires_at --database=langcoach \
  --collection-group=rate_limits --enable-ttl

# Provider key in Secret Manager (read from stdin so it stays out of shell history)
gcloud secrets create langcoach-provider-key --replication-policy=automatic --data-file=-

# Dedicated runtime identity with only what it needs
gcloud iam service-accounts create langcoach-run
gcloud projects add-iam-policy-binding $PROJECT \
  --member=serviceAccount:$SA --role=roles/datastore.user
gcloud secrets add-iam-policy-binding langcoach-provider-key \
  --member=serviceAccount:$SA --role=roles/secretmanager.secretAccessor

# Build from the Dockerfile with Cloud Build (image lands in the Artifact Registry
# repository "cloud-run-source-deploy") and deploy
gcloud run deploy langcoach --source . --region $REGION \
  --service-account $SA --allow-unauthenticated \
  --min-instances 0 --max-instances 2 --concurrency 20 \
  --cpu 1 --memory 512Mi --timeout 120 \
  --set-secrets LANGCOACH_API_KEY=langcoach-provider-key:latest \
  --set-env-vars LANGCOACH_STORE=firestore,LANGCOACH_FIRESTORE_DATABASE=langcoach,LANGCOACH_PROVIDER=gemini,LANGCOACH_OPEN_SIGNUP=true

gcloud run services describe langcoach --region $REGION --format='value(status.url)'
```

`--allow-unauthenticated` is required because the apps authenticate with device tokens, not
Google identities. To build into your own Artifact Registry repository instead of
`--source`:

```bash
gcloud artifacts repositories create langcoach --repository-format=docker --location=$REGION
gcloud builds submit --tag $REGION-docker.pkg.dev/$PROJECT/langcoach/server:latest
gcloud run deploy langcoach --image $REGION-docker.pkg.dev/$PROJECT/langcoach/server:latest ...
```

Values containing commas (such as `LANGCOACH_PRICES`) need a different delimiter:
`--update-env-vars '^@^LANGCOACH_PRICES={"m":{"input":1,"output":2}}'`.

All request-path Firestore lookups are by document id and the admin queries use
single-field equality filters, so no composite indexes are needed.

## Operations

The admin CLI talks to the store directly. Against production, authenticate with
`gcloud auth application-default login` and set:

```bash
export LANGCOACH_STORE=firestore LANGCOACH_FIRESTORE_PROJECT=$PROJECT
alias lc='uv run --extra gcp langcoach-admin'
```

**Open sign-ups**

Each sign-up is a one-device invite labelled `Free`, with an id starting with `o`. They
show up in `list-invites` and `usage`; act on one by its id (`lc revoke-invite o1a2b3c4d5e6`).
To stop new sign-ups without touching existing ones, set `LANGCOACH_OPEN_SIGNUP=false`.

**Invites**

```bash
lc create-invite --label mina                                   # prints the code once
lc create-invite --label jun --daily-usd 0.25 --monthly-usd 2 --max-devices 2
lc list-invites
lc revoke-invite mina        # by label or id; invalidates all of its device tokens at once
lc reset-devices mina        # invalidates tokens but keeps the invite, e.g. after reinstalls
```

Codes look like `XXXX-XXXX-XXXX-XXXX` (80 bits, Crockford base32). They are matched
case-insensitively, ignoring dashes and spaces, with `O`/`I`/`L` read as `0`/`1`/`1`. Only
SHA-256 hashes of codes and tokens are stored, so a lost code cannot be recovered: create a
new invite.

**Usage**

```bash
lc usage                     # current UTC month: per user and global
lc usage --month 2026-11
```

Each `/v1/chat` request also emits one JSON log line (`event`, `user`, `user_id`, `tier`,
`model`, `status`, `input_tokens`, `output_tokens`, `cost_micro`, `latency_ms`). Prompts,
replies, tokens and keys are never logged. In Cloud Logging:
`jsonPayload.event="chat" AND jsonPayload.status>=400`.

**Caps**

```bash
lc set-caps mina --daily-usd 1 --monthly-usd 10                 # one person
gcloud run services update langcoach --region $REGION \
  --update-env-vars LANGCOACH_DAILY_USD=0.25,LANGCOACH_GLOBAL_MONTHLY_USD=10   # defaults / global
```

Per-invite overrides win over the defaults. Cap changes apply to the next request; spend
already recorded in the current period still counts.

**Emergency kill switch**, fastest first:

```bash
lc pause                     # immediate, no deploy: /v1/chat returns 503 service_paused
lc resume

gcloud run services update langcoach --region $REGION \
  --update-env-vars LANGCOACH_KILL_SWITCH=true                  # new revision, ~30 s

# Last resort: revoke the key in the provider console. This stops spend regardless of
# the state of this service.
```

`pause` is checked inside the same transaction as the budget reservation, so it takes
effect on all instances at once.

**Recommended backstop.** This service bounds what it sends to the provider; it cannot see
other use of the same key. Use a key dedicated to this service and set a spend limit or
budget alert on the provider side as an independent second line.

**Rotating the provider key**

```bash
gcloud secrets versions add langcoach-provider-key --data-file=-
gcloud run services update langcoach --region $REGION \
  --update-secrets LANGCOACH_API_KEY=langcoach-provider-key:latest
```

## Known limits

- Rate limits are fixed windows, so a caller can send up to twice the limit across a window
  boundary. Spend is still capped by the budget.
- `--max-instances 2 --concurrency 20` bounds in-flight requests at 40. Every budget
  reservation writes the global counter document; Firestore serialises those writes, which
  is fine at this scale and would be the first bottleneck at a much larger one.
- SQLite is for local development. Cloud Run's filesystem is ephemeral; use Firestore there.
