# Cadence

An AI post composer and auto-scheduler for X, built with Sinatra. The spec is in [docs/prd.md](docs/prd.md).

## Run it

```sh
bundle install
cp .env.example .env        # fill in the secrets (see below)
bin/tweet-composer          # web app on port 9292 plus the publishing worker
```

`bin/tweet-composer` runs both processes in the foreground; Ctrl-C stops both. To run in the background:

```sh
bin/tweet-composer start      # logs go to log/web.log and log/worker.log
bin/tweet-composer status
bin/tweet-composer logs
bin/tweet-composer restart    # after changing .env or pulling code
bin/tweet-composer stop
```

`PORT` (default 9292) and `BIND` (default 0.0.0.0) can be set in `.env`. Database migrations run on each start.

In development, sign-in emails are written to the log, and the login page also shows the link.

### Secrets

| Variable | What it's for |
|---|---|
| `SESSION_SECRET` | Cookie signing. `ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'` |
| `TOKEN_ENCRYPTION_KEY` | AES-256-GCM key for X tokens. `ruby -rsecurerandom -e 'puts SecureRandom.base64(32)'` |
| `ANTHROPIC_API_KEY` | Draft generation and refines |
| `X_CLIENT_ID`, `X_CLIENT_SECRET` | X OAuth 2.0 app. Callback URL: `$APP_URL/api/x/callback` |
| `CRON_SECRET` | Protects `POST /api/cron/publish` |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | Optional Google sign-in. Callback: `$APP_URL/auth/google/callback` |
| `SMTP_*`, `MAIL_FROM`, `ALERT_EMAIL` | Email. Without `SMTP_HOST`, emails go to the log |

Production uses Postgres: set `DATABASE_URL=postgres://…`, run `bundle exec rake migrate`, and set `RACK_ENV=production`, which also forces HTTPS.

## How it's put together

| Path | Role |
|---|---|
| `app.rb` | Sinatra routes: pages, sign-in, and the JSON API from PRD §9 |
| `lib/cadence/publisher.rb` | Claims due posts atomically, publishes, retries, marks missed posts |
| `lib/cadence/x_client.rb` | X API: OAuth PKCE, token refresh, media upload, create post |
| `lib/cadence/draft_writer.rb` | Claude drafts and refines, with structured JSON output |
| `lib/cadence/tweet_length.rb` | Server-side weighted length (X's counting rules) |
| `lib/cadence/notifier.rb` | Email, daily rate limits, schedule/time-zone parsing |
| `bin/worker` | Runs the publisher every minute |
| `public/js/` | Composer and queue UI; live counter uses the official `twitter-text` JS |

### Publishing never posts twice

1. A post is claimed with a conditional update (`scheduled` → `publishing`) before X is called, so overlapping workers can't both take it.
2. If an attempt ends without a clear answer (a timeout, a 5xx, or a crash mid-publish), the post is flagged `needs_dedupe_check`. Before trying again, the worker looks for identical text on the user's timeline.
3. Posts stuck in `publishing` for 5 minutes (from a killed worker) go back to the queue with that flag set.

### Scheduling the worker

Run `bin/worker` as a long-lived process. On a platform with cron instead, call `rake publish` every minute, or:

```sh
curl -X POST -H "Authorization: Bearer $CRON_SECRET" $APP_URL/api/cron/publish
```

Send the daily digest with `rake digest`, once a day.

## Tests

```sh
bundle exec rake test
```

X is stubbed with WebMock, and Claude with a fake client.
