# The command reference: fpclassify. The format is in
# docs/dev/reference-format.md.

command fpclassify {
    area math
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {fpclassify NUMBER}
    summary {Gives the class of a number as a double: zero, subnormal, normal, infinite, or nan.}
    description {
        Reads NUMBER as a double and gives one of these words:
        - `zero` for 0.0 and -0.0;
        - `subnormal` for a number smaller in magnitude than the smallest normal double, about 2.2e-308;
        - `normal` for each other finite number;
        - `infinite` for `Inf` and `-Inf`, and for an integer too large for a double;
        - `nan` for NaN.

        An integer counts as the double nearest to it, so `fpclassify 5` is `normal`. The command is in Tcl 9.1 only.
    }
    returns {One of `zero`, `subnormal`, `normal`, `infinite`, and `nan`.}
    see {{tcl::mathfunc isnormal} {tcl::mathfunc issubnormal} {tcl::mathfunc isinf} {tcl::mathfunc isnan} frexp}
    argument NUMBER {
        type number
        summary {An integer of any size, a float, or NaN.}
    }
    example {fpclassify 1.5} normal
    example {fpclassify 0} zero
    example {fpclassify -0.0} zero
    example {fpclassify 1e-310} subnormal
    example {fpclassify Inf} infinite
    example {expr {[fpclassify NaN] eq "nan"}} 1 -note {NaN gives the word nan.}
    example {fpclassify [expr {2**2000}]} infinite
    error {fpclassify x} {expected number but got "x"} {TCL VALUE NUMBER}
    error {fpclassify} {wrong # args: should be "fpclassify floatValue"} {TCL WRONGARGS}
    error {fpclassify 1 2} {wrong # args: should be "fpclassify floatValue"} {TCL WRONGARGS}
}
