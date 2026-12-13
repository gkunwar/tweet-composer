# Cadence — Product Requirements Document

**Product:** Cadence, an AI post composer and auto-scheduler for X (Twitter)
**Version:** 1.0 (MVP)
**Build target:** Sinitra
**Status:** Ready for build

---

## 1. Summary

Cadence turns what's on your mind into ready-to-publish X posts. The user types some context, picks a mood, and optionally adds an image. AI writes several drafts in the user's voice. The user picks one, edits it, and either posts it immediately or schedules it. At the scheduled time, Cadence publishes it to the user's X account automatically, with no manual step and no need to keep the app open.

## 2. Problem

Posting consistently on X is hard. People have things worth sharing but struggle to phrase them well, stay within 280 characters, match their tone to the moment, and post at good times. Existing schedulers handle timing but not writing. AI chat tools handle writing but not publishing. Cadence does both in one flow.

## 3. Goals and non-goals

### Goals
- Go from a raw thought to a published or scheduled post in under 60 seconds.
- Drafts should sound like the user, not like a brand or a bot.
- Scheduled posts publish automatically and reliably, within 2 minutes of their scheduled time.
- Never post twice, never post something the user didn't approve.

### Non-goals (v1)
- Other networks (LinkedIn, Threads, Bluesky). The design should allow adding them later.
- Threads (multi-post chains), polls, and quote posts.
- Team accounts and approval workflows.
- Analytics beyond basic post status.
- Replying to or reading other users' posts.

## 4. Target users

| Persona | Need |
|---|---|
| Indie founder / builder | Shares progress updates and launches; short on time, wants to post daily without overthinking. |
| Creator / professional | Wants a consistent voice and good posting times; plans posts ahead for the week. |
| Casual poster | Has thoughts and moments to share but freezes at the blank box. |

## 5. User stories

1. As a user, I connect my X account once and stay connected until I disconnect.
2. As a user, I describe what's going on in free text and Cadence drafts posts from it.
3. As a user, I pick a mood (or type my own) so the drafts match how I feel.
4. As a user, I attach an image, and the AI considers it when writing; the image is posted with the text.
5. As a user, I see 3 distinct drafts, edit any of them inline, and see a live character count.
6. As a user, I can one-tap refine a draft (Shorter, Punchier, Funnier, Add a question) or write my own from scratch.
7. As a user, I post a draft immediately with one click.
8. As a user, I schedule a draft for a specific date and time, or use presets (In 1 hour, Tonight 8 PM, Tomorrow 9 AM).
9. As a user, I see my upcoming posts, edit their text or time, post them early, or cancel them.
10. As a user, I see a history of posted items with links to the live posts on X.
11. As a user, I'm told clearly when a post fails and can retry it.
12. As a user, I can save a short voice profile ("how I write") so every draft starts from it.

## 6. Functional requirements

### 6.1 Authentication and X connection
- **FR-1.** Users sign up and log in with email (magic link) or Google.
- **FR-2.** Users connect an X account through **OAuth 2.0 Authorization Code flow with PKCE**.
  - Scopes: `tweet.read`, `tweet.write`, `users.read`, `offline.access`, `media.write`. Confirm the current scope names against X's developer docs at build time.
- **FR-3.** Store the access and refresh tokens **encrypted at rest**. Refresh access tokens automatically before they expire.
- **FR-4.** Show the connected account (handle and avatar) in settings, with a Disconnect button that revokes and deletes the tokens.
- **FR-5.** If a refresh fails (the user revoked access, for example), mark the account `needs_reconnect`, pause that user's scheduled posts, and show a banner asking them to reconnect.

### 6.2 Composer
- **FR-6. Context input.** A multi-line text field, max 4,000 characters, required.
- **FR-7. Mood picker.** A grid of preset moods (emoji plus label): Upbeat, Hyped, Chill, Reflective, Playful, Witty, Grateful, Frustrated, Professional. A free-text "describe your mood" field overrides the preset when filled in.
- **FR-8. Image upload (optional).**
  - Accept JPEG, PNG, WebP, and GIF up to 5 MB, by drag-and-drop or file picker.
  - Show a preview with a Remove control.
  - Store the image in object storage, never in the database.
- **FR-9. Options.**
  - Length: Short (under 120), Medium (under 200), or Long (up to 280).
  - Hashtags: None, or 1–2 relevant.
  - Emoji: on or off.
- **FR-10. Voice profile.** An optional text field in settings, max 1,000 characters, included in every generation prompt.
- **FR-11.** A "Write drafts" button with a loading state and a Stop button. A "Write my own" button adds a blank draft.

### 6.3 AI draft generation
- **FR-12.** Call the Anthropic Messages API **from the server only**. The API key never reaches the client.
  - Drafts: `claude-sonnet-5-5`.
  - Refinements: `claude-haiku-5-5`, for speed.
  - Docs: https://docs.claude.com/en/api/overview
- **FR-13.** Each generation returns exactly 3 drafts, each with an `angle` label and `text`. If an image is attached, send it to the model as an image input.
- **FR-14. Prompt rules.**
  - Write in the first-person voice of the user.
  - Respect the chosen length, hashtag, and emoji settings, with a hard maximum of 280 weighted characters.
  - Don't invent facts, numbers, or names that aren't in the context.
  - Reference an attached image naturally rather than captioning it.
  - Return JSON only.
- **FR-15. Server-side checks.**
  - Validate the JSON response and discard any empty draft.
  - If a draft is over 280 characters, auto-request a shorter version once, then flag it to the user if it's still too long.
- **FR-16. Refine actions.** Shorter, Punchier, Funnier, and Add a question each rewrite one draft while keeping its facts and mood.
- **FR-17. Rate limits.**
  - At most 30 generations and 100 refines per user per day, configurable.
  - When a user hits a limit, show a clear message saying so.

### 6.4 Draft editing
- **FR-18.** Each draft has an inline editable text area.
- **FR-19.** A live character counter uses X's weighted counting:
  - Each URL counts as 23 characters.
  - CJK characters and emoji count as 2.
  - Use the official `twitter-text` library.
- **FR-20.** The counter ring turns amber at 260 and red above 280. Post and Schedule are disabled above 280.

### 6.5 Posting and scheduling
- **FR-21. Post now.** The post is published immediately through the X API, and the result appears within the request (target under 5 seconds).
- **FR-22. Schedule.**
  - A date and time picker in the user's time zone, plus presets.
  - Times in the past can't be selected.
  - Store all times in UTC, along with the user's IANA time zone.
- **FR-23. Queue management.** Scheduled posts can be edited (text, time, image), posted now, or cancelled until the worker claims them.
- **FR-24. Publishing worker.** A background job runs every minute. In each run it:
  1. Claims due posts atomically, using `status = 'scheduled' AND scheduled_at <= now()` with row locking or an atomic update to `publishing`.
  2. Uploads the media to X, if there is any.
  3. Creates the post with the `media_ids`.
  4. Saves the returned `x_post_id` and sets `status = 'posted'`.
- **FR-25. Idempotency.** A post must never publish twice.
  - The worker claims a post before calling X.
  - On timeout or an ambiguous result, check the user's recent posts for identical text before retrying.
- **FR-26. Retries.**
  - Transient errors (5xx, network, 429): retry with exponential backoff (1 min, 5 min, 15 min), up to 3 attempts.
  - Permanent errors (duplicate content, auth revoked, content rejected): set `failed` with a readable reason.
- **FR-27. Late posts.** If the worker was down and a post is more than 12 hours overdue, mark it `missed` instead of posting it, and tell the user. The window is configurable.

### 6.6 Queue and history views
- **FR-28. Scheduled tab.** Shows upcoming posts sorted by time, each with:
  - relative time ("in 2 h") and absolute time
  - text, thumbnail, and mood
  - Edit, Post now, and Cancel actions
- **FR-29. Posted tab.** Shows the newest posts first, each with the time posted and a "View on X" link.
- **FR-30. Failed / missed tab.** Shows each post with the error reason, plus Retry and Reschedule actions.

### 6.7 Notifications
- **FR-31.** Send an email when a scheduled post fails or is missed. Optionally, send a daily digest of what posted.
- **FR-32.** Show in-app toasts for every user action (Posted, Scheduled, Cancelled, Failed).

## 7. Non-functional requirements

| Area | Requirement |
|---|---|
| Reliability | 99% of scheduled posts publish within 2 minutes of their scheduled time. Zero double posts. |
| Performance | First draft text appears in under 10 s. Page load (LCP) is under 2.5 s. |
| Security | X tokens encrypted with AES-256-GCM using a server-held key. Anthropic and X secrets only in server environment variables. Row-level security, so users only ever read their own rows. Use HTTPS only. |
| Privacy | Images and drafts belong to the user. "Delete my account" removes all data, revokes X tokens, and deletes the stored images. |
| Responsiveness | Works on mobile (360 px and up) and desktop. Supports light and dark mode. |
| Accessibility | WCAG 2.1 AA: keyboard reachable, visible focus, labelled controls, live regions for status. |
| Time zones | Every time shown is in the user's time zone. Daylight-saving transitions are handled by storing UTC. |
| Observability | Structured logs for every publish attempt (post id, attempt number, X status code). Alert when the failure rate exceeds 5% per hour. |

## 8. Data model

```text
users
  id (uuid, pk) | email | name | timezone (IANA) | voice_profile (text) | created_at

x_accounts
  id (uuid, pk) | user_id (fk, unique) | x_user_id | handle | avatar_url
  access_token_enc | refresh_token_enc | token_expires_at
  status: connected | needs_reconnect | disconnected
  created_at | updated_at

media
  id (uuid, pk) | user_id (fk) | storage_path | mime_type | size_bytes | width | height | created_at

posts
  id (uuid, pk) | user_id (fk) | text | mood | angle
  media_id (fk, nullable)
  status: draft | scheduled | publishing | posted | failed | missed | cancelled
  scheduled_at (timestamptz, nullable) | posted_at (timestamptz, nullable)
  x_post_id (nullable) | attempts (int, default 0) | last_error (text, nullable)
  next_attempt_at (timestamptz, nullable)
  created_at | updated_at
  INDEX (status, scheduled_at)

generations   -- for rate limiting and quality review
  id | user_id | kind: draft | refine | input_chars | had_image | model | latency_ms | created_at
```

## 9. API endpoints (server)

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/x/connect` | Start the X OAuth 2.0 PKCE flow |
| GET | `/api/x/callback` | Finish OAuth and store encrypted tokens |
| POST | `/api/x/disconnect` | Revoke and delete tokens |
| POST | `/api/media` | Upload an image to storage; returns `media_id` |
| POST | `/api/drafts/generate` | `{context, mood, media_id?, length, hashtags, emoji}` returns `{drafts:[{angle,text}]}` |
| POST | `/api/drafts/refine` | `{text, instruction, mood}` returns `{text}` |
| POST | `/api/posts` | Create a post: `{text, media_id?, mood, mode: "now" \| "schedule", scheduled_at?}` |
| PATCH | `/api/posts/:id` | Edit text, time, or media (only while `scheduled`) |
| POST | `/api/posts/:id/publish-now` | Publish a scheduled or failed post immediately |
| DELETE | `/api/posts/:id` | Cancel (sets `cancelled`) |
| GET | `/api/posts?status=` | List posts for the queue and history tabs |
| POST | `/api/cron/publish` | Worker entry point, protected by a cron secret |

## 10. X API integration

These endpoints were correct at the time of writing. Verify them against developer.x.com at build time.

- **Create post:** `POST https://api.x.com/2/tweets` with body `{"text": "...", "media": {"media_ids": ["..."]}}`.
- **Upload media:** `POST https://api.x.com/2/media/upload`, using a simple multipart upload for images with `media_category=tweet_image`. It returns a media id to attach to the post.
- **Token refresh:** `POST https://api.x.com/2/oauth2/token` with `grant_type=refresh_token`.
- **Rate limits:** Read the `x-rate-limit-remaining` and `x-rate-limit-reset` headers. On a 429, reschedule the attempt to the reset time.
- **API tier:** Posting requires an X developer app with write access. Tiers and pricing change often, so confirm the monthly post allowance and cost before launch.

## 11. Architecture

```text
[Browser: Composer / Queue UI]
        │ HTTPS
        ▼
[App server / API routes] ──► [Anthropic Messages API]  (drafts, refines)
        │        │
        │        └──────────► [X API]  (post now, media upload, OAuth)
        ▼
[Postgres]  ◄── [Scheduler: cron every 1 min] ──► [Publish worker] ──► [X API]
        │
[Object storage: images]          [Email service: failure alerts]
```

**Suggested stack**, if Sinitra lets you choose:
- Next.js (App Router) with TypeScript
- Postgres (for example, Supabase) with row-level security
- Supabase Storage or S3 for images
- Vercel Cron or Supabase scheduled functions for the 1-minute trigger
- Resend for email
- `twitter-text` for character counting

## 12. UX and screens

1. **Onboarding:**
   1. Sign in.
   2. Connect X.
   3. Optionally write a voice profile.
   4. Land on the composer.
2. **Composer** (two columns on desktop, stacked on mobile):
   - **Left:** context, mood grid, image drop zone, options, Write drafts / Write my own.
   - **Right:** draft cards (angle label, editable text, character ring, refine chips, Use this) and a send panel (Post now | Schedule toggle, date and time picker plus presets, primary button).
3. **Queue:** tabs for Scheduled, Posted, and Failed / Missed.
4. **Settings:** connected X account, time zone, voice profile, notification preferences, delete account.

**Copy principles:** plain verbs, sentence case, and the same name for an action throughout the flow ("Schedule post" leads to the toast "Scheduled for Tue 3:00 PM"). Error messages say what happened and how to fix it.

## 13. Edge cases

- The user edits a post at the moment the worker claims it. The edit is rejected with "This post is already publishing."
- The user disconnects X while posts are scheduled. Those posts are paused (`failed` with reason `account_disconnected`) and the user is notified.
- X returns a duplicate-content error. Mark the post `failed` with a readable reason and suggest editing the text.
- The image is too large or the wrong type. Reject it at upload with a clear message.
- A scheduled time falls in a daylight-saving gap. Store UTC and show the resolved local time before the user confirms.
- The AI returns invalid JSON or a refusal. Show "Couldn't write drafts, try again or rephrase", with no partial junk shown.
- Two worker runs overlap. Atomic claiming means each post is handled by only one run.

## 14. Acceptance criteria (MVP)

- [ ] A new user can sign up, connect X, generate drafts, and post one immediately, and it appears on their X profile.
- [ ] A post scheduled for 5 minutes ahead publishes automatically within 2 minutes of that time, with the browser closed.
- [ ] A post with an image publishes with the image attached.
- [ ] Editing or cancelling a scheduled post before its time works, and a cancelled post never publishes.
- [ ] Killing the worker mid-run and restarting it does not cause a double post.
- [ ] Revoking the app's access on X leads to a reconnect banner and paused posts, with no silent failures.
- [ ] A post over 280 weighted characters cannot be posted or scheduled.
- [ ] Every screen is usable at 360 px wide and by keyboard only.
- [ ] No secret or token is visible in client code or network responses.

## 15. Success metrics

| Metric | Target |
|---|---|
| Time from opening the composer to a post being sent or scheduled | Median under 60 s |
| Share of generated drafts that get used (posted or scheduled) | 40% or more |
| On-time publish rate (within 2 minutes) | 99% or more |
| Double posts | 0 |
| Users who schedule at least 3 posts in week 1 | 30% or more |

## 16. Milestones

| Phase | Scope |
|---|---|
| M1 — Foundations | Auth, database schema, X OAuth connect / disconnect, token encryption and refresh |
| M2 — Composer + AI | Context, mood, image upload, options, generate and refine drafts, character counting |
| M3 — Publish | Post now, media upload to X, posted history |
| M4 — Scheduling | Schedule UI, queue management, cron worker, retries, missed handling, failure emails |
| M5 — Polish | Voice profile, dark mode, accessibility pass, observability, rate limits, delete account |

## 17. Future (post-MVP)

- Threads, plus LinkedIn, Threads (Meta), and Bluesky publishing
- "Best time to post" suggestions based on the user's engagement
- Recurring posts and content calendars
- Learning the user's voice from their past posts (with consent)
- Basic analytics: impressions, likes, and replies per post
- Browser extension for capturing context quickly

