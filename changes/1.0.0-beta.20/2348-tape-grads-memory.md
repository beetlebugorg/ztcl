- **A training loop of `ztcl::tensor` tapes keeps its memory flat** (#2348): `tape params` and `tape grads` build their dicts with `foreach`. With `dict map`, a loop of tapes kept about 24 MB of each step alive, and the training of the search model of Flight Manual went past the limit of 2 GiB.
<!-- area: Modules -->
