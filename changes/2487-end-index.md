- **The index words `end` and `end-N` take a short path** (#2487): `lindex`, `lrange`, `lreplace`, and the other list commands read them with no full parse. The forth benchmark with the JIT off runs 12.8% fewer instructions.
<!-- area: Core -->
