<!-- area: Core -->
- **`regexp` with a back reference needs no cubic time** (#2599): `{(\w+)\s+\1}` on 4,000 characters with no match took more than 60 seconds. It now needs less than 10 milliseconds.
