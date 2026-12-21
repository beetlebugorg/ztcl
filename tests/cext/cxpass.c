/* The channel type of cxchan.c for tests/cext/cxpass.tcl, which passes
 * its channels between interpreters.
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#define Cxchan_Init Cxpass_Init
#include "cxchan.c"
