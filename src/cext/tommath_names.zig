//! The names of the slots of the table `tclTomMathStubs` of
//! `tclTomMathDecls.h` of Tcl 9.0.5 and 9.1.0 (ztcl#1363), from
//! `tclTomMath.decls`. `src/cext/tommath.zig` has their functions, and
//! `src/libtommath.zig` forwards their libtommath names. This file has no
//! import, so the build of libtommath.dll needs no option of libztcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

/// The names of the slots of `tclTomMathStubs` of Tcl 9.0.5 and 9.1.0,
/// with null for a reserved slot.
pub const names = blk: {
    var out: [81]?[]const u8 = @splat(null);
    for (.{
        .{ 0, "TclBN_epoch" },           .{ 1, "TclBN_revision" },       .{ 2, "TclBN_mp_add" },
        .{ 3, "TclBN_mp_add_d" },        .{ 4, "TclBN_mp_and" },         .{ 5, "TclBN_mp_clamp" },
        .{ 6, "TclBN_mp_clear" },        .{ 7, "TclBN_mp_clear_multi" }, .{ 8, "TclBN_mp_cmp" },
        .{ 9, "TclBN_mp_cmp_d" },        .{ 10, "TclBN_mp_cmp_mag" },    .{ 11, "TclBN_mp_copy" },
        .{ 12, "TclBN_mp_count_bits" },  .{ 13, "TclBN_mp_div" },        .{ 14, "TclBN_mp_div_d" },
        .{ 15, "TclBN_mp_div_2" },       .{ 16, "TclBN_mp_div_2d" },     .{ 18, "TclBN_mp_exch" },
        .{ 19, "TclBN_mp_expt_n" },      .{ 20, "TclBN_mp_grow" },       .{ 21, "TclBN_mp_init" },
        .{ 22, "TclBN_mp_init_copy" },   .{ 23, "TclBN_mp_init_multi" }, .{ 24, "TclBN_mp_init_set" },
        .{ 25, "TclBN_mp_init_size" },   .{ 26, "TclBN_mp_lshd" },       .{ 27, "TclBN_mp_mod" },
        .{ 28, "TclBN_mp_mod_2d" },      .{ 29, "TclBN_mp_mul" },        .{ 30, "TclBN_mp_mul_d" },
        .{ 31, "TclBN_mp_mul_2" },       .{ 32, "TclBN_mp_mul_2d" },     .{ 33, "TclBN_mp_neg" },
        .{ 34, "TclBN_mp_or" },          .{ 35, "TclBN_mp_radix_size" }, .{ 36, "TclBN_mp_read_radix" },
        .{ 37, "TclBN_mp_rshd" },        .{ 38, "TclBN_mp_shrink" },     .{ 41, "TclBN_mp_sqrt" },
        .{ 42, "TclBN_mp_sub" },         .{ 43, "TclBN_mp_sub_d" },      .{ 47, "TclBN_mp_ubin_size" },
        .{ 48, "TclBN_mp_xor" },         .{ 49, "TclBN_mp_zero" },       .{ 63, "TclBN_mp_cnt_lsb" },
        .{ 65, "TclBN_mp_init_i64" },    .{ 66, "TclBN_mp_init_u64" },   .{ 68, "TclBN_mp_set_u64" },
        .{ 69, "TclBN_mp_get_mag_u64" }, .{ 70, "TclBN_mp_set_i64" },    .{ 71, "TclBN_mp_unpack" },
        .{ 72, "TclBN_mp_pack" },        .{ 76, "TclBN_mp_signed_rsh" }, .{ 77, "TclBN_mp_pack_count" },
        .{ 78, "TclBN_mp_to_ubin" },     .{ 80, "TclBN_mp_to_radix" },
    }) |e| out[e[0]] = e[1];
    break :blk out;
};
