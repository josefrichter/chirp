# Chirp · a real-time chat on the BEAM, without Phoenix

A tiny live chat built with **[Elixir](https://elixir-lang.org) +
[Francis](https://hex.pm/packages/francis)** and **htmx** — no Phoenix, no
database, no Redis, no external infrastructure. It shows how little it takes to
get live, multi-user interactivity from plain Elixir and the BEAM.

There are two versions, on two branches:

- **`main` — the simple version.** Two files: `lib/chirp.ex` (one Francis module
  — the page, the WebSocket, and the render) and `lib/chirp/timeline.ex` (a
  GenServer holding the chirps). This is what the step-by-step tutorial builds.
- **`full` — the full-blown version.** The same app with the concerns split into
  modules, a second realtime transport (SSE + POST) alongside the WebSocket,
  ETS + a dump file for persistence across restarts, and a throwaway per-visitor
  identity.

## Run it

```sh
mix deps.get
mix francis.server
# open http://localhost:4000
```

Open two browser windows and chirp in one — it shows up live in both.

## How it works (the simple version)

- **`Chirp`** is the whole web app. `GET /` serves an htmx page; the
  `WS /socket` handler carries chirps both ways.
- A **`Registry`** (`keys: :duplicate`) is the pub/sub phone book: each socket
  subscribes on join, and a new chirp is dispatched to every subscriber. Francis
  pushes any message sent to a socket's process straight down that socket.
- **`Chirp.Timeline`** is a GenServer that remembers the chirps — a process that
  owns state and handles one message at a time, so there are no locks or races.
- **`Chirp.li/1`** turns a chirp into escaped HTML, rendered fresh each time.

It's the same idea as Phoenix LiveView's well-known
[15-minute Twitter clone](https://www.phoenixframework.org/blog/build-a-real-time-twitter-clone-in-15-minutes-with-live-view-and-phoenix-1-5),
built one layer lower — so the BEAM primitives (processes, `Registry`,
`GenServer`) are out in the open instead of behind a framework.
