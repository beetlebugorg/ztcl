<!-- area: Fixes -->
- **Fix the boolean of `-hyphenate` in `ztcl::typeset`** (#981). `no`, `off`, and `false` turn hyphenation off, and a word that is no boolean gives an error. The error of an unknown option of `svg` also names `-leading` and `-family`.
- **Fix the titles of the reference pages of a family of commands** (#981). The page of `tsv::set` has the title `tsv::set`, and not `tsv set`, and so have 124 others.
