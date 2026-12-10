# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tenant initech: a job that grows a list until the memory limit stops it.
set l {}
while 1 { lappend l [string repeat x 4096] }
