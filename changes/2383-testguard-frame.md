- **The suite runner keeps the frames of tcltest under the compute guard** (#2383): `testguard -onlimit` calls `RunTest` and adds no command between the body and `uplevel 1 $script`, so `info frame` gives the levels of tcltest again (info-22.8).
<!-- area: Tools -->
