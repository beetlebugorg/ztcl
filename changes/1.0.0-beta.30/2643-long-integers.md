<!-- area: Fixes -->
- **Speed up arithmetic on long integers** (#2643). An operation on integers of more than 308 digits no longer reads and writes their digits: an addition of 3,000 digits takes 0.6 us, from 75 us. `math::exact` of tcllib is one program that gains.
