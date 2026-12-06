"""Tailscale tailnet inspection and private Tailscale Serve management (never Funnel)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
from typing import Any


def find_tailscale_cli() -> str | None:
    override = os.getenv("ENO_TAILSCALE_BIN", "").strip()
    if override and Path(override).is_file() and os.access(override, os.X_OK):
        return override
    found = shutil.which("tailscale")
    if found:
        return found
    app_cli = Path("/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    if app_cli.is_file() and os.access(app_cli, os.X_OK):
        return str(app_cli)
    return None


def _cli_env() -> dict[str, str]:
    """
    Build a non-GUI environment for invoking the Tailscale CLI on macOS.
    `/Applications/Tailscale.app/Contents/MacOS/Tailscale` is a dual-mode Mach-O binary
    (both the AppKit GUI executable and the CLI). When spawned by a macOS GUI app such as
    `Eno Server.app` where launchd omits `TERM` and `SHLVL`, Tailscale assumes LaunchServices
    is launching a second GUI instance and fails with `Tailscale.CLIError error 3` unless
    `TERM` / `SHLVL` are set.
    """
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in {"__CFBundleIdentifier", "XPC_SERVICE_NAME", "XPC_FLAGS"}
    }
    if not env.get("TERM"):
        env["TERM"] = "dumb"
    if not env.get("SHLVL"):
        env["SHLVL"] = "1"
    if not env.get("PATH"):
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    return env


def _run_cli(cli: str, args: list[str], timeout: float = 4.0) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(
            [cli, *args],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
            env=_cli_env(),
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, "", type(exc).__name__


def inspect_tailscale(device_port: int = 8443) -> dict[str, Any]:
    cli = find_tailscale_cli()
    if not cli:
        return {
            "installed": False,
            "cli_path": None,
            "backend_state": "NotInstalled",
            "connected": False,
            "magic_dns_name": None,
            "tailscale_ips": [],
            "serve_enabled": False,
            "serve_urls": [],
            "recommended_host": None,
            "private_url": None,
            "remediation": "Install Tailscale from tailscale.com/download/mac and sign in on both your Mac and phone.",
        }

    code, out, err = _run_cli(cli, ["status", "--json"], timeout=2.5)
    if code != 0 or not out.startswith("{"):
        msg = (out or err or "Tailscale is stopped.").splitlines()[0][:200]
        state = "Stopped" if "stopped" in msg.lower() else "Unavailable"
        return {
            "installed": True,
            "cli_path": cli,
            "backend_state": state,
            "connected": False,
            "magic_dns_name": None,
            "tailscale_ips": [],
            "serve_enabled": False,
            "serve_urls": [],
            "recommended_host": None,
            "private_url": None,
            "remediation": "Open Tailscale.app on this Mac, click Connect, and ensure MagicDNS is enabled in your tailnet.",
        }

    try:
        data = json.loads(out)
    except json.JSONDecodeError:
        return {
            "installed": True,
            "cli_path": cli,
            "backend_state": "ParseError",
            "connected": False,
            "magic_dns_name": None,
            "tailscale_ips": [],
            "serve_enabled": False,
            "serve_urls": [],
            "recommended_host": None,
            "private_url": None,
            "remediation": "Check Tailscale.app connection status on this Mac.",
        }

    backend_state = str(data.get("BackendState") or "Unknown")
    self_node = data.get("Self") or {}
    dns_name = str(self_node.get("DNSName") or "").rstrip(".") or None
    ips = [str(ip) for ip in (data.get("TailscaleIPs") or self_node.get("TailscaleIPs") or []) if ip]
    connected = backend_state == "Running" and bool(dns_name or ips)

    serve_urls: list[str] = []
    s_code, s_out, _ = _run_cli(cli, ["serve", "status", "--json"], timeout=2.5)
    if s_code == 0 and s_out.startswith("{"):
        try:
            serve_cfg = json.loads(s_out)
            web_cfg = serve_cfg.get("Web") or {}
            for host_port in web_cfg:
                serve_urls.append(f"https://{host_port}")
            tcp_cfg = serve_cfg.get("TCP") or {}
            for port_key in tcp_cfg:
                if dns_name and f"https://{dns_name}:{port_key}" not in serve_urls:
                    serve_urls.append(f"https://{dns_name}:{port_key}")
        except json.JSONDecodeError:
            pass

    recommended_host = dns_name or (ips[0] if ips else None)
    private_url = serve_urls[0] if serve_urls else (f"https://{recommended_host}:{device_port}" if recommended_host else None)
    remediation = None
    if not connected:
        if backend_state == "NeedsLogin":
            remediation = "Sign in to your Tailscale account in Tailscale.app on this Mac."
        else:
            remediation = f"Tailscale state is '{backend_state}'. Enable Tailscale in the macOS menu bar."

    return {
        "installed": True,
        "cli_path": cli,
        "backend_state": backend_state,
        "connected": connected,
        "magic_dns_name": dns_name,
        "tailscale_ips": ips,
        "serve_enabled": bool(serve_urls),
        "serve_urls": serve_urls,
        "recommended_host": recommended_host,
        "private_url": private_url,
        "remediation": remediation,
    }


def configure_tailscale_serve(
    *,
    device_port: int,
    https_port: int = 8443,
    mode: str = "tls_passthrough",
) -> dict[str, Any]:
    """
    Exposes the local ENO device listener privately inside the tailnet via `tailscale serve` (NEVER Funnel).
    - `tls_passthrough`: forwards raw TLS packets via `--tcp <https_port> tcp://127.0.0.1:<device_port>` so the Mac's
      exact pinned DER leaf certificate is preserved end-to-end across Tailscale!
    - `https_proxy`: terminates TLS with Tailscale's `.ts.net` CA certificate via `--https=<https_port> https+insecure://127.0.0.1:<device_port>`
      for standard HTTPS/WSS browser compatibility as well as `TrustMode.tailscaleServeCa`.
    Does not reset or overwrite unrelated ports in `tailscale serve`.
    """
    status = inspect_tailscale(device_port=device_port)
    if not status["installed"] or not status["cli_path"]:
        return {"ok": False, "error": "tailscale_not_installed", "status": status}
    if not status["connected"]:
        return {"ok": False, "error": "tailscale_not_connected", "status": status}

    cli = status["cli_path"]
    # Check existing config so we never overwrite an unrelated port mapping.
    s_code, s_out, _ = _run_cli(cli, ["serve", "status", "--json"], timeout=2.5)
    if s_code == 0 and s_out.startswith("{"):
        try:
            cfg = json.loads(s_out)
            existing_tcp = (cfg.get("TCP") or {}).get(str(https_port))
            if existing_tcp and isinstance(existing_tcp, dict):
                fwd = str(existing_tcp.get("TCPForward") or "")
                if fwd and str(device_port) not in fwd:
                    return {
                        "ok": False,
                        "error": f"Tailscale Serve port {https_port} is already used by another local service ({fwd}).",
                        "status": status,
                    }
        except json.JSONDecodeError:
            pass

    if mode == "https_proxy":
        args = ["serve", "--bg", f"--https={https_port}", f"https+insecure://127.0.0.1:{device_port}"]
    else:
        args = ["serve", "--bg", f"--tcp={https_port}", f"tcp://127.0.0.1:{device_port}"]

    code, out, err = _run_cli(cli, args, timeout=6.0)
    updated = inspect_tailscale(device_port=device_port)
    if code != 0:
        return {
            "ok": False,
            "error": (err or out or "tailscale serve failed")[:240],
            "status": updated,
        }
    return {"ok": True, "mode": mode, "https_port": https_port, "status": updated}
