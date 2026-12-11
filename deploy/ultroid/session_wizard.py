#!/usr/bin/env python3
"""Generate a Telethon StringSession locally without sending it to a third party.

This helper is called by install-ubuntu.sh. It writes the session only to a private
file supplied by the installer; it never prints the session or sends it to Saved Messages.
"""

from __future__ import annotations

import asyncio
import getpass
import logging
import os
import re
import sys
from pathlib import Path


SESSION_RE = re.compile(r"[A-Za-z0-9_+/\-]+=*")


def fail(message: str) -> int:
    print(f"Session setup failed: {message}", file=sys.stderr)
    return 1


async def create_session(api_id: int, api_hash: str, output_path: Path) -> None:
    # Keep Telethon diagnostics off stdout: stdout is not used for the credential,
    # but suppressing logs also avoids accidentally displaying authentication data.
    logging.disable(logging.CRITICAL)
    from telethon import TelegramClient
    from telethon.errors import SessionPasswordNeededError
    from telethon.sessions import StringSession

    install_dir = Path(os.environ.get("ULTROID_INSTALL_DIR", "/opt/ultroid")).resolve()
    resolved_output = output_path.resolve(strict=False)
    if resolved_output.parent != install_dir or not resolved_output.name.startswith(
        ".session-bootstrap."
    ):
        raise ValueError("the requested output path is outside the private install directory")
    if output_path.is_symlink() or not output_path.is_file():
        raise ValueError("the private output file is missing or is a symlink")

    try:
        phone = getpass.getpass("Telegram phone number with country code (input hidden): ").strip()
        if not phone.startswith("+") or not phone[1:].isdigit():
            raise ValueError("enter the phone number in international format, for example +491234567890")

        client = TelegramClient(StringSession(), api_id, api_hash)
        try:
            await client.connect()
            if not await client.is_user_authorized():
                sent_code = await client.send_code_request(phone)
                code = getpass.getpass("Telegram login code (input hidden): ").strip()
                try:
                    await client.sign_in(
                        phone=phone,
                        code=code,
                        phone_code_hash=sent_code.phone_code_hash,
                    )
                except SessionPasswordNeededError:
                    password = getpass.getpass("Telegram two-step verification password (input hidden): ")
                    await client.sign_in(password=password)

            account = await client.get_me()
            if account is None or getattr(account, "bot", False):
                raise ValueError("the authenticated account is not a personal Telegram account")

            session = client.session.save()
            if len(session) < 100 or SESSION_RE.fullmatch(session) is None:
                raise ValueError("Telegram returned an unexpected session format")

            flags = os.O_WRONLY | os.O_TRUNC
            if hasattr(os, "O_NOFOLLOW"):
                flags |= os.O_NOFOLLOW
            fd = os.open(output_path, flags)
            try:
                os.fchmod(fd, 0o600)
                with os.fdopen(fd, "w", encoding="ascii", closefd=False) as handle:
                    handle.write(session)
                    handle.flush()
                    os.fsync(fd)
            finally:
                os.close(fd)
        finally:
            await client.disconnect()
    except Exception:
        try:
            output_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def main() -> int:
    if len(sys.argv) != 2:
        return fail("this script is intended to be called by the Ubuntu installer")
    try:
        api_id = int(os.environ["API_ID"])
        api_hash = os.environ["API_HASH"]
        if api_id <= 0 or re.fullmatch(r"[A-Fa-f0-9]{32}", api_hash) is None:
            return fail("API_ID/API_HASH format is invalid")
        output_path = Path(sys.argv[1])
        asyncio.run(create_session(api_id, api_hash, output_path))
        print("Telegram session created and saved to a private temporary file.", file=sys.stderr)
        return 0
    except (KeyError, ValueError, OSError) as exc:
        return fail(str(exc))
    except Exception as exc:  # Telethon/network/auth errors should not print session data.
        return fail(f"Telegram login could not be completed ({type(exc).__name__}: {exc})")


if __name__ == "__main__":
    raise SystemExit(main())
