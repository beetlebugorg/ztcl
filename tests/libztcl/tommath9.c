/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The bignum functions of a 9 level of libztcl (ztcl#1363), with the
 * names of libtommath, as a _tkinter built with TCL_WITH_EXTERNAL_TOMMATH
 * calls them, and our own prototypes with the mp_int of tclTomMath.h.
 * tools/libztcl/size9.tcl builds it against the 9.0 and 9.1 libraries and
 * runs it. Each check prints one line; the exit status is the count of
 * failed checks. */
#include <stdio.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef ptrdiff_t Size;
typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;
typedef size_t mp_digit;
typedef struct mp_int {
    int used, alloc;
    int sign;
    mp_digit *dp;
} mp_int;

#define MP_OKAY 0
#define MP_VAL -3
#define MP_BUF -5
#define MP_NEG 1

extern const char *Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern Tcl_Obj *Tcl_NewStringObj(const char *bytes, Size length);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, Size *lengthPtr);
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern Tcl_Obj *Tcl_NewBignumObj(mp_int *value);
extern int Tcl_GetBignumFromObj(Tcl_Interp *interp, Tcl_Obj *obj, mp_int *value);
extern const char *Tcl_PkgRequireEx(Tcl_Interp *interp, const char *name, const char *version, int exact, void *clientDataPtr);

extern int mp_init(mp_int *a);
extern void mp_clear(mp_int *a);
extern int mp_init_multi(mp_int *a, ...);
extern void mp_clear_multi(mp_int *a, ...);
extern int mp_read_radix(mp_int *a, const char *str, int radix);
extern size_t mp_ubin_size(const mp_int *a);
extern int mp_to_ubin(const mp_int *a, unsigned char *buf, size_t maxlen, size_t *written);
extern int mp_to_radix(const mp_int *a, char *str, size_t maxlen, size_t *written, int radix);
extern int mp_mul(const mp_int *a, const mp_int *b, mp_int *c);
extern int mp_div_d(const mp_int *a, mp_digit b, mp_int *q, mp_digit *r);
extern int mp_cmp(const mp_int *a, const mp_int *b);
extern int mp_neg(const mp_int *a, mp_int *b);
extern int mp_count_bits(const mp_int *a);
extern int mp_unpack(mp_int *rop, size_t count, int order, size_t size, int endian, size_t nails, const void *op);
extern int mp_pack(void *rop, size_t maxcount, size_t *written, int order, size_t size, int endian, size_t nails, const mp_int *op);
extern int mp_signed_rsh(const mp_int *a, int b, mp_int *c);
extern int TclBN_mp_init(mp_int *a);

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static const char *text(mp_int *a, int radix) {
    static char buf[200];
    size_t n = 0;
    if (mp_to_radix(a, buf, sizeof buf, &n, radix) != MP_OKAY || n != strlen(buf) + 1) return "?";
    return buf;
}

static const char *num = "123456789012345678901234567890";
static const unsigned char be[13] = {0x01, 0x8E, 0xE9, 0x0F, 0xF6, 0xC3, 0x73, 0xE0, 0xEE, 0x4E, 0x3F, 0x0A, 0xD2};

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();

    /* Test 2 of the issue. */
    mp_int a;
    unsigned char bytes[32];
    size_t n = 0;
    check("mp_init and mp_read_radix", mp_init(&a) == MP_OKAY && mp_read_radix(&a, num, 10) == MP_OKAY);
    check("mp_ubin_size", mp_ubin_size(&a) == 13);
    check("mp_to_ubin gives the big-endian bytes",
          mp_to_ubin(&a, bytes, sizeof bytes, &n) == MP_OKAY && n == 13 && memcmp(bytes, be, 13) == 0);
    check("mp_to_ubin with too little room", mp_to_ubin(&a, bytes, 12, &n) == MP_BUF);
    check("mp_to_radix in base 10 and 16",
          strcmp(text(&a, 10), num) == 0 && strcmp(text(&a, 16), "18EE90FF6C373E0EE4E3F0AD2") == 0);

    mp_int b, c, q;
    check("mp_init_multi", mp_init_multi(&b, &c, &q, NULL) == MP_OKAY);
    check("mp_mul", mp_mul(&a, &a, &b) == MP_OKAY &&
                        strcmp(text(&b, 10), "15241578753238836750495351562536198787501905199875019052100") == 0);
    mp_digit r = 99;
    check("mp_neg and mp_div_d", mp_neg(&a, &c) == MP_OKAY && c.sign == MP_NEG &&
                                     mp_div_d(&c, 7, &q, &r) == MP_OKAY && r == 0 &&
                                     strcmp(text(&q, 10), "-17636684144620811271604938270") == 0);
    check("mp_cmp", mp_cmp(&c, &a) < 0 && mp_cmp(&a, &c) > 0 && mp_cmp(&a, &a) == 0);
    check("mp_signed_rsh of a negative value rounds down",
          mp_read_radix(&c, "-5", 10) == MP_OKAY && mp_signed_rsh(&c, 1, &q) == MP_OKAY && strcmp(text(&q, 10), "-3") == 0);
    check("mp_read_radix of a bad digit", mp_read_radix(&c, "12x", 10) == MP_VAL);

    uint32_t words[4] = {0};
    size_t got = 0;
    check("mp_pack and mp_unpack",
          mp_pack(words, 4, &got, -1, 4, -1, 0, &a) == MP_OKAY && got == 4 &&
              mp_unpack(&c, got, -1, 4, -1, 0, words) == MP_OKAY && mp_cmp(&a, &c) == 0);
    check("mp_count_bits", mp_count_bits(&a) == 97);

    /* The slots of the public table. */
    Tcl_Obj *o = Tcl_NewBignumObj(&a);
    check("Tcl_NewBignumObj gives the decimal text and clears the mp_int",
          strcmp(Tcl_GetStringFromObj(o, NULL), num) == 0 && a.dp == NULL && a.used == 0);
    mp_int g;
    check("Tcl_GetBignumFromObj of a hex text with _",
          Tcl_GetBignumFromObj(in, Tcl_NewStringObj("-0x1_0000_0000_0000_0000", -1), &g) == 0 &&
              g.sign == MP_NEG && strcmp(text(&g, 16), "-10000000000000000") == 0);
    mp_clear(&g);
    check("Tcl_GetBignumFromObj of a small int", Tcl_GetBignumFromObj(in, Tcl_NewStringObj("42", -1), &g) == 0 && strcmp(text(&g, 10), "42") == 0);
    mp_clear(&g);
    check("Tcl_GetBignumFromObj of a word",
          Tcl_GetBignumFromObj(in, Tcl_NewStringObj("abc", -1), &g) == 1 &&
              strcmp(Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL), "expected integer but got \"abc\"") == 0);

    /* The package of the table, as the stub library reads it. */
    struct {
        int magic;
        void *hooks;
        int (*epoch)(void);
        int (*revision)(void);
    } *tm = NULL;
    const char *v = Tcl_PkgRequireEx(in, "tcl::tommath", "9.0", 0, &tm);
    check("tcl::tommath gives its table", v && tm && tm->epoch() == 0 && tm->revision() == 0);
    check("package Tcl 9.0", Tcl_PkgRequireEx(in, "Tcl", "9.0", 0, NULL) != NULL);

    mp_clear_multi(&b, &c, &q, NULL);
    check("mp_clear_multi", b.dp == NULL && c.dp == NULL && q.dp == NULL);
    check("TclBN_mp_init", TclBN_mp_init(&b) == MP_OKAY && b.used == 0 && b.dp != NULL);
    mp_clear(&b);
    return failed;
}
