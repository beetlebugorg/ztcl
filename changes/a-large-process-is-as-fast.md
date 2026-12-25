<!-- area: Core -->
- **`interp alias` and the event loop take the same time in a large process** (#2383). An alias made or deleted read all commands of the interpreter, and one turn of the event loop read all timers that wait. With 100,000 commands an alias took 3 ms, and with 20,000 timers a turn took 0.2 ms. Now an alias is found by its name, and the timers are in the order of their time.
