<!-- area: Core -->
- **`tsv::lpop` and `tsv::lpush` run no script for their index** (#2597): a procedure `::lindex` that changed the shared array made them use memory that was free. An index that is not valid is now an error.
