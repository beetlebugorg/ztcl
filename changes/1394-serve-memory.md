- **`ztcl serve` takes less memory** (#1394). Each worker has a pool of its own, so the memory stays at the size of the largest request. Before, a server on more than one CPU core grew to some hundred megabytes in ten minutes under load.
<!-- area: Tools -->
