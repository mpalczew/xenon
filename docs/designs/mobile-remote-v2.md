# Phone remote

A web page served by Xenon lets you read and drive your terminals from a phone (see also
the native iOS & iPadOS client in `docs/designs/ios-client.md`). Code:
`crates/xenon_phone`: the server, its own process `xenon-phone.service`, with HTTP,
WebSocket, pairing and frames in its private `remote` module.

## Decisions

- **Tailnet only.** The server listens on the Tailscale address and loopback, never the
  local network. It speaks plain HTTP, so on shared Wi-Fi anyone could read the device
  token. Don't add a LAN fallback; task password prompts rely on this too.
- **The phone server serves phones, not the window.** Phones work with no window open. A
  terminal made from the phone shows up in the window as an unselected tab. Scrolling is
  per phone and never moves the computer.
- **Terminals only.** No editors, diffs or file views on the phone.
- **The phone never steals focus on the computer.** Opening a workspace or tab, starting
  a task, or closing a tab doesn't change what the computer shows; closing a workspace
  asks the window over `ipc.sock` without raising it.
- **Pairing code in the URL fragment,** so it never reaches a request line or log. It
  stays valid after the sheet closes, because a home-screen app has its own storage and
  the user types the code there.
- **The phone keeps its own light or dark.** Programs pick colors for the computer's
  background, so the page lifts any text color below 4.5:1 contrast.
- **Send waits before Enter,** so a program that detects pastes (Codex) doesn't swallow
  it.
- **A phone resizes a tab only while the computer is idle on it** (30 seconds). Typing
  on the computer gives the size back; with several phones, the smallest wins.

## Limits

- Taps are clicks only while the program has mouse mode on; the phone server reads that
  mode from its own emulator copy, so the cursor and the mouse mode are exact.
- No TLS, so no push notifications or offline mode.
