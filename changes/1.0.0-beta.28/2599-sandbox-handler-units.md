<!-- area: Core -->
- **The compute limit stops a channel handler with no command** (#2599). Each run of a `fileevent` handler now uses one compute unit, so a script such as a space on a ready channel no longer runs forever.
