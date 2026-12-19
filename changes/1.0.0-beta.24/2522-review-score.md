- **The ledger scores each review agent** (#2522): a land commit carries `Reviewer: NAME MODEL` and `Review: F1 fixed, F2 false, ...`; the lander counts the marks, `./dev ledger reviews` gives the true rate of each reviewer and model, and `./dev land` warns on a review with no marks.
<!-- area: Tools -->
