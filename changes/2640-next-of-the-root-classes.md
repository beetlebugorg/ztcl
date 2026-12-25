<!-- area: Fixes -->
- **`next` works in a mixin of `oo::class` and `oo::object`** (#2640). It gave `invalid command name "next"`, so no program could make a class after that, and `oo::util` of tcllib did not load.
