# The command reference: noise3. The format is in
# docs/dev/reference-format.md.

command noise3 {
    area math
    since 1.0.0-beta.1
    synopsis {noise3 X Y Z}
    synopsis {expr {noise3(X, Y, Z)}}
    synopsis {expr {noise2(X, Y)}}
    summary {Gives smooth gradient noise at a point of three coordinates, a float from about -1 to 1.}
    description {
        Gives the gradient noise of Ken Perlin at the point (X, Y, Z): a value that changes smoothly from point to point, for shapes and textures. The value is from about -1 to 1, and it is 0.0 at each point with three whole coordinates.

        The same point gives the same value in each run. The noise seed of the interpreter chooses the pattern. A script has no command to change it, and a child interpreter or a thread gets the seed of its parent.

        `expr` has the same function as `noise3(X, Y, Z)`, and `noise2(X, Y)` is `noise3(X, Y, 0)`. The function in `expr` and the vector code of a point proc give the same bits as the command.
    }
    returns {A float.}
    see {{tcl::mathfunc rand} expr}
    argument X {
        type number
        summary {The x coordinate.}
    }
    argument Y {
        type number
        summary {The y coordinate.}
    }
    argument Z {
        type number
        summary {The z coordinate.}
    }
    example {noise3 0.5 0.5 0.5} 0.25
    example {noise3 1.3 2.7 0.1} 0.018466478307916694
    example {noise3 1 2 3} 0.0 -note {Each point with whole coordinates gives 0.0.}
    example {expr {noise3(0.5, 0.5, 0.5)}} 0.25
    example {expr {noise2(0.5, 0.5) == [noise3 0.5 0.5 0]}} 1
    error {noise3 x 0 0} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    error {noise3 0 0} {wrong # args: should be "noise3 x y z"} {TCL WRONGARGS}
    error {expr {noise3(1, 2)}} {not enough arguments for math function "noise3"} {TCL WRONGARGS}
    difference {Tcl has no `noise3` and no `noise2`.}
}
