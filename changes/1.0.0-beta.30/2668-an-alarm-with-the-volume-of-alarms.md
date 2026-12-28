<!-- area: Platforms -->
- **Add `-category alarm` to `ztcl::audio`** (#2668). On Android the
  output opens with the usage of an alarm, so its sound has the volume
  of alarms and plays on a phone whose music is at zero. On iOS it
  plays as `playback`: in Silent mode, and with the screen locked. The
  other categories keep the usage of media on Android.
