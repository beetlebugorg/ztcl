<!-- area: Core -->
- **An empty branch or an empty group is valid after `(?e)`** (#2599): `regexp {(?e)a|} x` gives 1. It was an error.
