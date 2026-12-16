<!-- area: Core -->
`info cmdcount` of an interpreter no longer goes down after an alias of a child calls back into it: the call keeps the count of the interpreter and adds its own commands. (#2383)
