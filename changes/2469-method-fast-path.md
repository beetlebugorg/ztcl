- **Faster method calls** (#2469): a method with a compiled body takes the fast path of a proc call and reuses the cells of its frame, and the chain cache picks its set with no hash of the method name. A method call with parameters and locals costs 11 % fewer instructions, and richards runs 16 % faster.
<!-- area: JIT -->
