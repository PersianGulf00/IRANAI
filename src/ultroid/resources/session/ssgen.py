#!/usr/bin/env python3
# Ultroid - UserBot
# Copyright (C) 2021-2026 TeamUltroid
#
# This file is a part of < https://github.com/TeamUltroid/Ultroid/ >
# Please read the GNU Affero General Public License in LICENSE.
"""The legacy session generator is disabled in this deployment copy."""

import sys


def main() -> int:
    print(
        "Legacy session generation is disabled. Use deploy/ultroid/install-ubuntu.sh "
        "to create a Telethon session locally and store it privately.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
