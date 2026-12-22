- **A guest of `-isolation vm` ends when its channel closes** (#1330): a `close` of a channel with `-blocking 0` kills the programs and deletes the guest at once. Before, the guest stayed until its programs ended. A limit that stops the script and the delete of an interpreter end these guests too.
<!-- area: ztcl::vm -->
