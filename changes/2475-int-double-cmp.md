- **An integer past 2^53 compares with a double exactly.** `9007199254740993 > 9007199254740992.0` is 1, as in tclsh. The interpreter and tier 2 of the JIT rounded the integer to a double first, and called the two equal (#2475).
<!-- area: Core -->
