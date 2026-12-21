- **`gamma()` gives the correctly rounded result** on each tested input, with the same bits on each platform and in WebAssembly, in place of `std.math.gamma` of Zig, which was off by up to several ulp (#2515).
<!-- area: Compatibility -->
