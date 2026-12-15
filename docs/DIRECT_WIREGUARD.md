# Connect directly to the Azure server

The app talks WireGuard straight to the VM. No Azure SDK, API key or backend is involved in the VPN connection itself.

| Setting | Value |
| --- | --- |
| Name | CyberVPN Korea (Azure region: Korea Central) |
| Endpoint | `20.249.15.56:51820`, UDP |
| Server public key | `SOdeKlcU99Hc08oYhbbdWvIkbV5wtxR1QixrAWPQijE=` |
| First client | `10.8.0.2/32` |
| DNS / MTU / keepalive | `1.1.1.1` / `1280` / `25` |

These values are public and live in `lib/src/azure_server.dart`. **Never put a PrivateKey or PresharedKey in that file or anywhere else in the repository.** `*.conf` is already in `.gitignore`.

## First phone: use client1.conf

1. On the VM, print the config: `sudo cat /etc/wireguard/client1.conf`
2. Copy it to the phone privately, as a file or as text.
3. Disconnect the official WireGuard app. Two devices must not use the same key at once.
4. In CyberVPN, open **Add server**, then **Import .conf** or **Paste**. The app recognises the server and fills in the name and flag.
5. Tap **Add server**, tap the orb, and accept Android's VPN request.
6. When the status says **Connected**, open **Settings → Verify**. The exit IP should be `20.249.15.56`.
7. Delete the copied file or message.

Importing is safer than typing: if client1 uses a `PresharedKey`, the server ignores the phone without it.

## Another phone: make its own key

Each phone needs its own key and address.

1. Open **Add server → CyberVPN Korea**, then tap **New key**.
2. Change `Address` to a free one, for example `10.8.0.3/32`.
3. Copy the public key shown at the top and save the tunnel.
4. On the VM, add the phone. This also writes it to the config, so it survives a restart:

   ```bash
   printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.8.0.3/32\n' 'PHONE_PUBLIC_KEY' | sudo tee -a /etc/wireguard/wg0.conf
   sudo bash -c 'wg syncconf wg0 <(wg-quick strip wg0)'
   ```

The backend in `server/backend` automates these steps for several users.

## What the app does

| Feature | How it works |
| --- | --- |
| Status | "Connected" needs a WireGuard handshake from the last 3 minutes. A tunnel without one shows "Connecting…". |
| Duration, data, speed | Read from the running tunnel once a second. Nothing is simulated. They restart when the tunnel restarts. |
| Network switching | The WireGuard engine continues over the new network when the phone moves between Wi-Fi and mobile data. |
| Reconnecting | The engine keeps retrying by itself. If the server stays silent for about 45 seconds while the app is open, the app also restarts the tunnel, then waits longer between attempts (up to 5 minutes). |
| DNS leaks | DNS goes through the tunnel. If a full-tunnel config has no `DNS` line, the app uses `1.1.1.1`. |
| IPv6 leaks | IPv6 is routed into the tunnel, so it can't go around it (Settings → Block IPv6 leaks). |
| Private keys | Encrypted with a key held in the Android Keystore, and left out of backups. |

## Limits

- **Kill switch:** only Android can block traffic while the tunnel is down or restarting. In Android's VPN settings, turn on *Always-on VPN* and *Block connections without VPN* for CyberVPN. An app cannot turn these on for you.
- **App restarts happen only while the app is open.** Android doesn't let a background app start a VPN service. The engine's own retries continue in the background.
- **Ping** is the time of a TCP connection to port 22. It stays empty if the Azure firewall blocks SSH from the phone. The VPN still works.
- **Android only.** There is no iOS or desktop engine in this project.

## If it stays on "Connecting…"

1. Azure → the VM → Networking: is there an inbound rule that allows **UDP** 51820?
2. On the VM: `sudo wg show`. If the phone's public key is missing, the server doesn't know it. If it is listed without a handshake, packets aren't arriving, or the keys or PresharedKey don't match.
3. Is another device connected with the same key?

## Build

```powershell
powershell -ExecutionPolicy Bypass -File tool/build_apk.ps1
```

This project uses the official `com.wireguard.android:tunnel` library rather than the `wireguard_flutter` package. It is the engine from the WireGuard Android app, and it provides the handshake times and byte counters shown above.
