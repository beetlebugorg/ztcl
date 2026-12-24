<!-- area: Core -->
- **An ended coroutine gives back its stack at once** (#2582): the stack of a coroutine past the pool waited for the collector, and an old word that looked like an address in it kept its 1 MB for as long as that word stayed. The stack of a coroutine that did not end stays only for its first address.
