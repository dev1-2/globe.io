Globe Runner — Dart reimplementation of the TikTok async runner

Overview

This project is a minimal Dart backend built to run on Globe (Globe is optimized for Dart) and reproduces the core behaviour of your Python runner:
- Periodically fetch configuration from the remote API
- Extract the videoId for a given TikTok URL
- Place orders for services when they become available
- Rotate proxies and API keys
- Provide a `/health` and `/state` endpoint for monitoring

Important notes about persistence

The project uses a local `globe_state.json` file to store `nextAvailable` timestamps. On Globe and similar platforms local filesystem writes are ephemeral across deploys or restarts. For production you should use Globe KV or Globe DB (or an external database) for durable state. See "Persistence" below.

Quick start (local)

1) Install Dart SDK (>=2.18)
2) From `globe_runner/`:

```bash
dart pub get
dart run bin/main.dart
```

Or set env vars and run:

```bash
export VIDEO_URL="https://www.tiktok.com/@trendstore622/photo/7589090047979195670"
export PROXIES="127.0.0.1:8080,127.0.0.1:8081"
export API_KEYS="key1,key2"
export CONCURRENCY=4
dart run bin/main.dart
```

Deploying to Globe (high level)

1) Push this repository to GitHub (or a new branch). Globe integrates via GitHub.
2) In Globe dashboard, create a new project -> Import from GitHub -> select this repo.
3) Configure build and run:
   - Build command: `dart pub get`
   - Start command: `dart run bin/main.dart`
4) Set environment variables in the Globe project settings (VIDEO_URL, PROXIES, API_KEYS, CONCURRENCY, SCHEDULE_INTERVAL_SEC).
5) Deploy. Monitor `/health` and `/state` endpoints.

Persistence recommendations

- For reliable `nextAvailable` storage use Globe DB or Globe KV:
  - Globe KV: small key/value store for lightweight state.
  - Globe DB: full DB for larger state.
- If you want me to adapt the code to use Globe KV/DB, provide access details or I can add an abstract interface and instructions.

Next steps I can implement for you (pick one):
- Wire Globe KV/DB for persistent state (recommended).
- Add retries/backoff and better parsing of server messages.
- Add unit tests and CI for the Dart code.
