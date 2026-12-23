- **`ztcl::dns resolve ?-type A|AAAA? ?-timeout MS? ?-command PREFIX? NAME`** (#2598) gives the addresses of a host name with no connection, on Linux, macOS, and Windows. It needs the capability `socket`. The new rules `dns:NAME`, `dns:*.SUFFIX`, and `dns:*` of `--net allow=LIST` allow only the lookup of a name: `socket` refuses the name and its addresses as before.
<!-- area: Modules -->
