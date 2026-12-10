# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tenant globex: build a text of 200,000 bytes and count its words.
set text [string repeat "lorem ipsum dolor sit amet " 8000]
llength [split [string trim $text] " "]
