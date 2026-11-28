# References of ztcl::tensor

The tensor value and the kernels of `src/tensor/` follow these sources. No code comes from them.

| Source | What it gives |
|---|---|
| G. L. Steele, D. Lea, C. H. Flood, "Fast splittable pseudorandom number generators", OOPSLA 2014, and the public domain reference code of splitmix64 by S. Vigna | The random generator of `rand`, `randn`, and `perm`. |
| G. E. P. Box, M. E. Muller, "A note on the generation of random normal deviates", Annals of Mathematical Statistics 29 (1958) | The normal values of `randn`. |
| R. A. Fisher, F. Yates, and D. Knuth, The Art of Computer Programming, volume 2, section 3.4.2 | The shuffle of `perm`. |
| The array semantics of NumPy (numpy.org/doc, "Broadcasting") | The broadcast rule of the binary commands. |
