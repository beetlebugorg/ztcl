- **The rule `in:` of a network policy**: `--net allow=in:192.168.0.0/16:8087` lets the devices of a range connect to a server of the script, with no connection out and no DNS answer in the range, so the guard against DNS rebinding holds.
<!-- area: Core -->
