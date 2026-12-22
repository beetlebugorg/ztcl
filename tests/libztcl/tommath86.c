/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The bignum functions that a _tkinter of Tcl 8.6 imports, in libztcl at
 * 8.6 (ztcl#1968), built against the headers of Tcl 8.6.16 of
 * packaging/libztcl/include: mp_init, mp_clear, mp_read_radix,
 * mp_unsigned_bin_size, and mp_to_unsigned_bin_n, which the headers turn
 * into the TclBN_ names, and Tcl_NewBignumObj and Tcl_GetBignumFromObj.
 * tools/libztcl/size9.tcl builds and runs it at 8.6. Each check prints
 * one line; the exit status is the count of failed checks. */
#include <stdio.h>
#include <string.h>
#include <tcl.h>
#include <tclTomMath.h>

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();

    /* 2^70, as _tkinter reads a bignum. */
    static const char *num = "1180591620717411303424";
    mp_int a;
    check("mp_init and mp_read_radix", mp_init(&a) == MP_OKAY && mp_read_radix(&a, num, 10) == MP_OKAY);
    check("digits of 28 bits in an unsigned int",
          sizeof(mp_digit) == 4 && a.used == 3 && a.dp[2] == (1u << 14) && a.dp[0] == 0 && a.dp[1] == 0);
    check("mp_unsigned_bin_size", mp_unsigned_bin_size(&a) == 9);
    unsigned char bytes[16];
    unsigned long n = 8;
    check("mp_to_unsigned_bin_n with too little room", mp_to_unsigned_bin_n(&a, bytes, &n) == MP_VAL && n == 8);
    n = sizeof bytes;
    static const unsigned char want[9] = {0x40, 0, 0, 0, 0, 0, 0, 0, 0};
    check("mp_to_unsigned_bin_n gives the big-endian bytes",
          mp_to_unsigned_bin_n(&a, bytes, &n) == MP_OKAY && n == 9 && memcmp(bytes, want, 9) == 0);

    Tcl_Obj *o = Tcl_NewBignumObj(&a);
    check("Tcl_NewBignumObj gives the decimal text", strcmp(Tcl_GetString(o), num) == 0);
    mp_int g;
    check("Tcl_GetBignumFromObj of -2**70",
          Tcl_GetBignumFromObj(in, Tcl_NewStringObj("-1180591620717411303424", -1), &g) == TCL_OK &&
              g.sign == MP_NEG && g.used == 3 && g.dp[2] == (1u << 14));
    mp_clear(&g);
    check("Tcl_GetBignumFromObj of a word",
          Tcl_GetBignumFromObj(in, Tcl_NewStringObj("abc", -1), &g) == TCL_ERROR &&
              strcmp(Tcl_GetStringResult(in), "expected integer but got \"abc\"") == 0);
    check("mp_clear", (mp_clear(&a), a.dp == NULL && a.used == 0));
    return failed;
}
