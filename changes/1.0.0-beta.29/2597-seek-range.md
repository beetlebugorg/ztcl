<!-- area: Core -->
- **`seek` past the range of a wide integer** (#2597): a seek of a reflected channel to a place outside the range stopped the program. It now gives the error `invalid argument`.
