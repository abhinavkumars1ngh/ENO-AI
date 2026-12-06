# Remote Access with Tailscale (Tailnet)

Tailscale lets your iPhone or Android phone reach your Mac's local ENO backend from anywhere (cellular, work Wi-Fi, travel) over an encrypted WireGuard mesh — **without opening router ports or exposing ENO to the public internet**.

> ENO intentionally supports only private tailnet access (`tailscale serve`) and direct tailnet IPs. It **never** enables `tailscale funnel`.

## Prerequisites

1. A free [Tailscale](https://tailscale.com) account.
2. Tailscale installed and signed in to the **same tailnet** on:
   - Your Mac running **Eno Server**
   - Your iPhone and/or Android phone running **ENO**
3. In the [Tailscale Admin Console → DNS](https://login.tailscale.com/admin/dns):
   - Enable **MagicDNS**
   - Enable **HTTPS Certificates** (needed for Option A below)

Verify on your Mac that Tailscale is running:

```sh
tailscale status
```

## Option A: Tailscale Serve HTTPS (Recommended)

Tailscale Serve terminates TLS inside your private tailnet using a valid `.ts.net` certificate trusted by iOS and Android.

1. Start **Eno Server** on your Mac and click **Start backend**.
2. In the **Eno Server** window, open the **Tailscale** section and click **Enable Tailscale Serve** — or run manually from Terminal:
   ```sh
   tailscale serve --bg --https=8443 https+insecure://127.0.0.1:8443
   ```
   (Adjust `8443` if you configured a different device port.)
3. Verify the serve status:
   ```sh
   tailscale serve status
   ```
   You should see your Mac's MagicDNS address (`https://<your-mac>.<your-tailnet>.ts.net:8443`) proxying to `https+insecure://127.0.0.1:8443`.
4. In **Eno Server**, select your `.ts.net` hostname as the invitation host and click **New QR invitation**.
5. On your phone, open ENO → **Settings → Local Mode** → scan the QR code (or choose **Tailscale Serve HTTPS (.ts.net)** and enter `<your-mac>.<your-tailnet>.ts.net` and port `8443`).

To disable Tailscale Serve later:

```sh
tailscale serve --https=8443 off
```

## Option B: Direct Tailscale IP (`100.x.y.z`) with Pinned Self-Signed TLS

If you do not want to enable Tailscale HTTPS certificates, you can pair directly over your Mac's `100.x.y.z` Tailscale IP:

1. Find your Mac's Tailscale IP:
   ```sh
   tailscale ip -4
   ```
2. Start **Eno Server** on your Mac. The backend automatically includes detected Tailscale IPs in its self-signed TLS certificate SANs.
3. Set **Address shown in QR** to your `100.x.y.z` address and click **New QR invitation**.
4. Scan the QR code from your phone. ENO pins the exact SHA-256 certificate fingerprint (`TrustMode.pinnedSelfSigned`).

## Troubleshooting

- **Phone cannot connect over cellular**: Confirm the Tailscale VPN toggle is **ON** on both the Mac and the phone, and that your Mac is awake (use `caffeinate` or macOS Energy settings to prevent sleep while away).
- **`Tailscale.CLIError` on macOS**: If you installed the App Store / standalone `Tailscale.app`, ENO automatically looks for `/Applications/Tailscale.app/Contents/MacOS/Tailscale` and sets a non-GUI environment. You can override the binary path via `ENO_TAILSCALE_BIN`.
- **Certificate mismatch after changing host**: Stop and restart the backend in **Eno Server** so `tls.py` regenerates/updates SANs, then generate a fresh QR invitation.
- **Never use `127.0.0.1` or `localhost` on your phone**: On iOS and Android, `localhost` refers to the phone itself, not your Mac.
