#!/usr/bin/env python3
# Ultroid - UserBot
# Copyright (C) 2021-2026 TeamUltroid
#
# This file is a part of < https://github.com/TeamUltroid/Ultroid/ >
# Please read the GNU Affero General Public License in LICENSE.
"""The upstream standalone local bootstrap is disabled in this deployment copy."""

import sys


def main() -> int:
    print(
        "The legacy standalone bootstrap is disabled. For Ubuntu, use "
        "deploy/ultroid/install-ubuntu.sh; it installs into an isolated virtual "
        "environment and does not delete existing project directories.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
