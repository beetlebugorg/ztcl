<!-- area: Fixes -->
- **Fix a TLS channel with `-blocking 0` that waited in a write** (#2666): `puts` and `flush` stopped the whole program until the peer read. The channel now keeps the bytes that the peer has no room for, and the event loop sends them.
