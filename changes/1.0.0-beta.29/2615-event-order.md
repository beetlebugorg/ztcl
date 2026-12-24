- **Ready events run in the order of Tcl** (#2615): a script that depends on
  the old order can act differently now. When a channel is ready for both
  `readable` and `writable`, the script that was added last runs first.
  Before, `readable` was always first. The scripts of the channels that are
  ready run before the timers that are due. Before, the timers were first.
  For example, this gave `readable writable`, and now gives `writable readable`
  as tclsh does, when `$s` has input: `fileevent $s readable {puts readable; gets $s}`,
  then `fileevent $s writable {puts writable; fileevent $s writable {}}`.
