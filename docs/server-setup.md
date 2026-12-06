# Connecting Troupe to your Hermes server

Troupe works with a stock Hermes installation. Follow the [v0.23.3 Webapp instructions](https://github.com/NousResearch/hermes-agent/blob/v0.23.3/website/docs/user-guide/desktop.md#use-the-desktop-workspace-from-a-browser).
Version 0.23.3 is the tested baseline; validate other versions rather than
assuming every future release has the same contract. The commands below run
on the Hermes host as its normal owner account. For Docker, run Hermes CLI
commands inside the existing container, against its persistent home; edit the
mounted configuration rather than creating a second installation. Messaging
platform setup and the separate OpenAI-compatible API on port 8642 are not
prerequisites for Troupe.

1. **Configure model access.** Complete normal Hermes onboarding and verify a
   real reply on the server. Create the bots/profiles to use in Hermes. Bot Mode
   is built in and on by default; it needs no separate plugin or enable flag.
   A catalog entry alone does not prove the provider account can run that model.
2. **Configure password login.** Troupe requires the built-in `basic` provider
   with password support. OAuth-only, token-only and local one-use-link sign-in
   are not supported. Set a unique username/password (or the supported password
   hash) and a persistent signing secret in the Hermes owner's `.env`. Edit
   secrets locally; keep real values out of shell history, Git and support reports.
3. **Enable and build Webapp.** Use the example below. Keep the gateway running
   through Hermes's normal service setup, preferably across host reboots.
4. **Provide device-reachable HTTPS.** Use a certificate trusted by the device
   and a reverse proxy or tunnel forwarding to Webapp. Password authentication
   is intended for trusted networks. HTTPS alone does not replace Hermes's
   recommendation to use OAuth/OIDC for an internet-facing deployment; Troupe
   does not yet support that sign-in method.
   On a trusted network or VPN, you can [use HTTP instead](#use-http-on-a-private-network).
5. **Verify from the device.** Open the base address in its browser,
   sign in and send a harmless message. Then use that same base address and
   password credentials in Troupe.

The password provider's standard environment keys are:

```dotenv
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=your-user
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="replace-with-a-unique-password"
HERMES_DASHBOARD_BASIC_AUTH_SECRET="replace-with-a-persistent-random-secret"
```

These are placeholders. Generate the signing secret with `openssl rand -base64 32`
and paste the result into `.env`. On POSIX, protect that file with mode 0600.
Retain the secret across restarts. A service must load the same owner home and
authentication settings as the CLI. This login is separate from the model
provider's subscription login or API key.

For an HTTPS proxy/tunnel running **on the same host**, replace the example
hostname below and forward it to `http://127.0.0.1:9120`:

```sh
hermes config set webapp.enabled true
hermes config set webapp.host 127.0.0.1
hermes config set webapp.port 9120
hermes config set webapp.public_url https://hermes.example.com
hermes webapp --build-only
hermes gateway restart
hermes webapp --status
```

Set up the gateway through the normal Hermes installation workflow first; the
restart applies settings to that gateway. A proxy in another container or host
cannot reach this loopback binding. Follow the upstream
[container networking instructions](https://github.com/NousResearch/hermes-agent/blob/v0.23.3/website/docs/user-guide/docker.md)
and choose an appropriate binding/network, restricted to the intended trusted
network or proxy. Forward to the Webapp port, not the old dashboard port.

The HTTPS frontend must preserve API paths, cookies and query strings, support
WebSocket upgrades at `/api/ws`, and allow long-lived streaming connections.
Its request/message limits must accommodate a 12 MiB file encoded as base64
plus JSON overhead. A dedicated hostname at `/` is the simplest documented
setup; test path-prefix routing separately. Troupe does not configure TLS,
routers, tunnels or the server firewall.

For a non-loopback proxy, also set Hermes's `dashboard.trusted_proxies` to the
proxy's actual IP or a bounded network shared only by the proxy and Hermes.
Despite its name, this setting also applies to Webapp. The proxy must supply
the correct external host and `X-Forwarded-Proto: https`; Hermes accepts these
forwarded headers only from trusted peers, affecting sign-in and Secure cookies.
Do not trust all addresses. The Docker guide's **Behind a tunnel or reverse
proxy** example covers this topology.

## Use HTTP on a private network

Troupe 0.2.1 and later also accept HTTP addresses. HTTP doesn't encrypt your
password or chats, so use it only on a network you trust or over a VPN such as
Tailscale. Make the Webapp reachable from your other devices:

```sh
hermes config set webapp.enabled true
hermes config set webapp.host 0.0.0.0
hermes config set webapp.port 9120
hermes webapp --build-only
hermes gateway restart
```

`0.0.0.0` listens on every network interface, so use the server's firewall to limit
port 9120 to your private network or VPN. In Troupe, enter the server's address, such
as `http://<machine>.<tailnet>.ts.net:9120` or `http://192.168.1.10:9120`.

HTTP doesn't encrypt your password or chats, so use it only on a network you trust or
with a VPN such as Tailscale. Otherwise, something else at that address could receive
your password.

## Continue older conversations

Back up Hermes first. Chats created before native gateway ownership can be
readable but need adoption before you can continue them. On the server, as the
existing Hermes owner:

```sh
hermes sessions adopt
# For a named profile, replace work with the intended profile:
hermes -p work sessions adopt
```

Opening the chat once in native Hermes Desktop, TUI or CLI also adopts it. Some
histories, including runs from a separate WebUI agent, stay read-only by design.
Do not recreate chats or copy database rows to get around that. See the
[upstream migration explanation](https://github.com/NousResearch/hermes-agent/blob/v0.23.3/website/docs/user-guide/desktop.md#use-the-desktop-workspace-from-a-browser).
Wait for active work to finish before adopting chats. Afterward, update the address
saved in Troupe to the Webapp address and allow sharing again for it.

## Troubleshooting

| Symptom | Check / next action |
| --- | --- |
| The App Store version 0.2.0 rejects an HTTP address | Update Troupe, or supply trusted HTTPS |
| Login works but model selection reports unsupported | Confirm the URL reaches the gateway-hosted Webapp, check the tested Hermes version and native capabilities; do not infer support from `/api/health` alone |
| Unsupported authentication | Enable the supported password provider on the intended trusted installation; OAuth-only/token-only servers cannot sign in to this client |
| Connection times out or streaming disconnects | Check device network access, DNS, gateway uptime, proxy WebSocket upgrades and streaming timeouts |
| Reauthentication required after every gateway restart | Configure and retain a stable password-provider signing secret in the environment the service actually loads |
| Login succeeds but no bots appear | Create the intended bots/profiles in Hermes and refresh; check that this is the correct gateway/home |
| Old chat is readable but cannot continue | Adopt it as described above; do not create a duplicate chat |
| Model catalog loads but inference fails | Check that bot's provider credentials, model entitlement and provider availability on the server |
| Attachments fail through a proxy | Check upload/message limits, base64 overhead and permissions on the Hermes profile's storage |
| A send or decision is uncertain | Refresh authoritative state; do not repeat the write or resend blindly |
