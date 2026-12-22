# The command reference: ztcl::dns. The format is in
# docs/dev/reference-format.md.

command ztcl::dns {
    area ztcl
    since 1.0.0-beta.28
    capability socket
    flags {--allow event,socket}
    setup {
        package require ztcl::dns
    }
    synopsis {ztcl::dns resolve ?-type A|AAAA? ?-timeout MS? ?-command PREFIX? NAME}
    summary {Gives the addresses of a host name, with no connection.}
    description {
        Load the module with `package require ztcl::dns`. It needs the capability `socket`. The command is also `ztcl::dns::resolve`. WebAssembly builds do not have the module.
    }
    returns {The result of the subcommand.}
    page modules/dns/
    names {ztcl::dns::resolve}
    see {socket ztcl::socket vwait}
    example {
        ztcl::dns resolve localhost
    } {127.0.0.1 ::1}
    error {ztcl::dns bogus} {unknown or ambiguous subcommand "bogus": must be resolve} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::dns} {wrong # args: should be "ztcl::dns subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand resolve {
        synopsis {ztcl::dns resolve ?-type A|AAAA? ?-timeout MS? ?-command PREFIX? NAME}
        summary {Looks up a host name.}
        description {
            NAME is a host name, an address, or `localhost`. The hosts file of the system comes first, then the resolver of `socket`.

            The network policy must allow the lookup before a query goes out: `any`, a host rule that matches the name, or a rule `dns:NAME`, `dns:*.SUFFIX`, or `dns:*`. A rule of `dns:` allows no connection. An address and `localhost` need no rule.

            With no `-command`, the command waits: it yields in a coroutine, runs the event loop outside one, and blocks when there is no event loop.
        }
        returns {The list of the addresses, or an empty string with `-command`.}
        see {socket}
        argument NAME {
            type {host name or address}
            summary {The name to look up.}
        }
        example {
            ztcl::dns resolve 192.0.2.7
        } {192.0.2.7} -note {An address gives itself, with no query.}
        example {
            catch {ztcl::dns resolve www.example.com} msg opts
            dict get $opts -errorcode
        } {ZTCL NET DENIED} -note {The default policy, `loopback`, allows no lookup. No query goes out.}
        option -type {
            value TYPE
            type string
            values {A AAAA}
            summary {Gives only the IPv4 addresses (A) or only the IPv6 addresses (AAAA).}
            description {With no `-type`, the result has the addresses of both families.}
            example {
                ztcl::dns resolve -type A localhost
            } {127.0.0.1}
            error {ztcl::dns resolve -type TXT localhost} {bad type "TXT": must be A or AAAA} {TCL LOOKUP INDEX type TXT}
        }
        option -timeout {
            value MS
            type {integer, 1 or more}
            default 5000
            summary {The longest time of the lookup, in milliseconds.}
            description {The time of the embedder is the default and the maximum: 5,000 in the `ztcl` program.}
            example {
                ztcl::dns resolve -timeout 1000 127.0.0.1
            } {127.0.0.1}
            error {ztcl::dns resolve -timeout 0 localhost} {bad timeout "0": must be 1 or more milliseconds} {ZTCL DNS TIMEOUT}
        }
        option -command {
            value PREFIX
            type {command prefix}
            summary {Returns at once, and the event loop runs PREFIX with NAME and the result.}
            description {The result is `ok LIST` or `error TEXT`. The option needs the capability `event`.}
            example {
                proc found {name result} {set ::answer [list $name $result]}
                ztcl::dns resolve -type A -command found localhost
                vwait answer
                set answer
            } {localhost {ok 127.0.0.1}}
            error {ztcl::dns resolve -command {} localhost} {bad command prefix: the list is empty} {ZTCL DNS COMMAND}
        }
        error {ztcl::dns resolve www.example.com} {couldn't resolve "www.example.com": the network policy does not allow the lookup} {ZTCL NET DENIED}
        error {ztcl::dns resolve {a b}} {couldn't resolve "a b": a name has letters, digits, hyphens, underscores, and dots} {POSIX EINVAL {invalid argument}}
    }
}
