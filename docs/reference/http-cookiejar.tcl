# The command reference: http::cookiejar. The format is in
# docs/dev/reference-format.md.

command http::cookiejar {
    area system
    since 1.0.0-beta.19
    capability package
    module sqlite
    flags {--allow package,sqlite,clock}
    tcl 9.1
    setup {
        package require cookiejar
        http::cookiejar configure -offline 1
    }
    synopsis {http::cookiejar configure ?OPTION? ?VALUE?}
    synopsis {http::cookiejar new ?FILE?}
    synopsis {http::cookiejar create NAME ?FILE?}
    synopsis {JAR getCookies PROTOCOL HOST PATH}
    synopsis {JAR storeCookie OPTIONS}
    synopsis {JAR lookup ?HOST? ?KEY?}
    synopsis {JAR forceLoadDomainData}
    synopsis {JAR policyAllow OPERATION DOMAIN PATH}
    summary {Keeps the cookies of the package http in an SQLite database.}
    description {
        The package `cookiejar` 0.2.0 is in Tcl 9.1 only, in a build with the module `sqlite`. `package require cookiejar` loads it, so the class needs the capabilities `package`, `sqlite`, and `clock`. `http::config -cookiejar JAR` gives the jar to the package `http`, which then calls `getCookies` for each request and `storeCookie` for each cookie of a reply.

        A jar keeps the session cookies in memory, and the persistent cookies in FILE, or in memory with no FILE. A file needs the capability `file` too. A cookie for a domain that is a public suffix, such as `com`, is refused. With no `-domainfile`, only a domain of one label is a public suffix. A `-domainfile` in the format of the Public Suffix List, or that file compressed with gzip, gives the full rules. With `-offline 0`, the jar also fetches the list of `-domainlist` each `-domainrefresh` milliseconds, which needs the event loop and the capability `socket`. Each `-purgeold` milliseconds, a jar deletes the expired cookies and the oldest cookies past `-retain`; with no event loop, it does neither by itself.

        `configure` with no OPTION gives the names of the options, with OPTION its value, and with VALUE sets it for each jar. The options are `-domainfile`, `-domainlist`, `-domainrefresh`, `-loglevel` (`debug`, `info`, `warn`, or `error`), `-offline`, `-purgeold`, `-retain`, and `-vacuumtrigger`.

        `getCookies` gives the cookies for a request as a list of names and values, the cookies of the widest domain first. `storeCookie` takes a dictionary with the keys `key`, `value`, `secure`, `domain`, `origin`, `path`, `hostonly`, and `expires` for a persistent cookie. `lookup` with no argument gives the domains of the jar, with HOST the names of its cookies, and with KEY the value of one cookie.
    }
    returns {The value of an option, a jar, or the cookies.}
    see {http}
    difference {Tcl 8.6 has no package `cookiejar`.}
    names {http::cookiejar}
    example {http::cookiejar configure -loglevel} info
    example {set j [http::cookiejar new]; $j storeCookie {key a value 1 secure 0 domain example.com origin www.example.com path / hostonly 0}; $j getCookies http www.example.com /} {a 1}
    example {set j [http::cookiejar new]; $j storeCookie {key a value 1 secure 0 domain example.com origin www.example.com path / hostonly 0}; $j lookup example.com a} 1
    error {http::cookiejar configure -bogus} {bad option "-bogus": must be -domainfile, -domainlist, -domainrefresh, -loglevel, -offline, -purgeold, -retain, or -vacuumtrigger} {TCL LOOKUP INDEX option -bogus}
    error {http::cookiejar configure -retain x} {expected positive integer but got "x"} NONE
}
