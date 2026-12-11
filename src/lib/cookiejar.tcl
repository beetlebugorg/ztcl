# The package cookiejar 0.2.0: the cookie jar of the http package, kept
# in an SQLite database. src/tcllib.zig has this file. It follows the
# behavior of library/cookiejar/cookiejar.tcl of Tcl 9.1 as its manual
# page (cookiejar.n) and httpcookie.test give it: the names, the options,
# the error texts, and the two tables of cookies. The code is new.
#
# A jar keeps the session cookies in the table sessionCookies, a table of
# the connection only, and the persistent cookies in persistentCookies, in
# the file of the jar or in memory. A cookie is the key of its host or
# domain, its path, its name, and whether it is for that host only. A new
# cookie replaces the cookie with the same key in both tables.
#
# A domain that is a public suffix, such as com or co.uk, takes no cookie.
# With no -domainfile, a domain of one label is a public suffix. A
# -domainfile in the format of the Public Suffix List (or that file with
# gzip) gives the full rules. With -offline 0 the jar also fetches the
# list of -domainlist every -domainrefresh milliseconds, as Tcl does; a
# failed fetch keeps the rules it has.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require Tcl 9
package require sqlite3
package require http 2.8.4
package require tcl::idna 1.0

namespace eval ::http {
    variable cookiejar_options [dict create \
        -domainfile {} \
        -domainlist https://publicsuffix.org/list/public_suffix_list.dat \
        -domainrefresh 86400000 \
        -loglevel info \
        -offline 0 \
        -purgeold 3600000 \
        -retain 1000 \
        -vacuumtrigger 200]
}

::oo::class create ::http::cookiejar {
    variable purgeTimer refreshTimer deletions rules

    self method configure {{optionName {}} {optionValue {}}} {
        set name $optionName
        set value $optionValue
        set n [llength [info level 0]]
        upvar #0 ::http::cookiejar_options opts
        set names [lsort [dict keys $opts]]
        if {$n == 2} {
            return $names
        }
        set name [::tcl::prefix match -message option $names $name]
        if {$n == 3} {
            return [dict get $opts $name]
        }
        switch -- $name {
            -loglevel {
                set value [::tcl::prefix match -message "log level" \
                    {debug info warn error} $value]
            }
            -offline {
                if {![string is boolean -strict $value]} {
                    return -code error "expected boolean value but got \"$value\""
                }
                set value [expr {!!$value}]
            }
            -domainrefresh - -purgeold - -retain - -vacuumtrigger {
                if {![string is entier -strict $value] || $value <= 0} {
                    return -code error "expected positive integer but got \"$value\""
                }
            }
        }
        dict set opts $name $value
        if {$name in {-domainrefresh -offline -domainlist}} {
            foreach jar [info class instances [self]] {
                [info object namespace $jar]::my PostponeRefresh
            }
        }
        return $value
    }

    constructor {{path {}}} {
        set purgeTimer {}
        set refreshTimer {}
        set deletions 0
        set rules {}
        if {$path eq {}} {
            sqlite3 [namespace current]::db :memory:
        } else {
            sqlite3 [namespace current]::db $path
        }
        db eval {
            CREATE TABLE IF NOT EXISTS persistentCookies (
                id INTEGER PRIMARY KEY,
                secure INTEGER NOT NULL,
                domain TEXT NOT NULL COLLATE NOCASE,
                path TEXT NOT NULL,
                key TEXT NOT NULL,
                value TEXT NOT NULL,
                originonly INTEGER NOT NULL,
                expiry INTEGER NOT NULL,
                lastuse INTEGER NOT NULL,
                creation INTEGER NOT NULL);
            CREATE UNIQUE INDEX IF NOT EXISTS persistentUnique
                ON persistentCookies (domain, path, key, originonly);
            CREATE TEMP TABLE IF NOT EXISTS sessionCookies (
                id INTEGER PRIMARY KEY,
                secure INTEGER NOT NULL,
                domain TEXT NOT NULL COLLATE NOCASE,
                path TEXT NOT NULL,
                key TEXT NOT NULL,
                value TEXT NOT NULL,
                originonly INTEGER NOT NULL,
                lastuse INTEGER NOT NULL,
                creation INTEGER NOT NULL);
            CREATE UNIQUE INDEX IF NOT EXISTS temp.sessionUnique
                ON sessionCookies (domain, path, key, originonly);
        }
        my PostponePurge
        my PostponeRefresh
    }

    destructor {
        catch {after cancel $purgeTimer}
        catch {after cancel $refreshTimer}
        catch {db close}
    }

    # The database command, for a test that looks inside.
    forward Database db

    method Log {level msg} {
        set levels {debug info warn error}
        set at [lsearch $levels [::http::cookiejar configure -loglevel]]
        if {[lsearch $levels $level] >= $at} {
            ::http::Log "[string toupper $level]: $msg"
        }
    }

    # With no event loop (no command after), a jar purges and refreshes
    # nothing by itself.
    method PostponePurge {} {
        catch {after cancel $purgeTimer}
        set purgeTimer {}
        if {![llength [info commands ::after]]} return
        set purgeTimer [after [::http::cookiejar configure -purgeold] \
            [namespace code {my PurgeCookies}]]
    }

    method PostponeRefresh {} {
        catch {after cancel $refreshTimer}
        set refreshTimer {}
        if {![::http::cookiejar configure -offline]
                && [llength [info commands ::after]]} {
            set refreshTimer [after [::http::cookiejar configure -domainrefresh] \
                [namespace code {my RefreshDomains}]]
        }
    }

    # Fetches the list of -domainlist. A failure keeps the rules.
    method RefreshDomains {} {
        set refreshTimer {}
        try {
            set tok [::http::geturl [::http::cookiejar configure -domainlist]]
            try {
                if {[::http::ncode $tok] == 200} {
                    set rules [my ParseRules [::http::data $tok]]
                }
            } finally {
                ::http::cleanup $tok
            }
        } on error msg {
            my Log warn "no domain list: $msg"
        }
        my PostponeRefresh
    }

    method forceLoadDomainData {} {
        set file [::http::cookiejar configure -domainfile]
        if {$file eq {}} {
            set rules {}
            return
        }
        set f [open $file rb]
        try {
            set data [read $f]
        } finally {
            close $f
        }
        if {[string match *.gz $file]} {
            set data [zlib gunzip $data]
        }
        set rules [my ParseRules [encoding convertfrom utf-8 $data]]
        return
    }

    # The rules of a list in the format of the Public Suffix List: a
    # dict of each rule to its kind, `plain`, `wild` (*.x), or `except`
    # (!x).
    method ParseRules {text} {
        set out {}
        foreach line [split $text \n] {
            set line [lindex [split [string trim $line]] 0]
            if {$line eq {} || [string match //* $line]} continue
            set line [::tcl::idna encode [string tolower $line]]
            if {[string match {\*.*} $line]} {
                dict set out [string range $line 2 end] wild
            } elseif {[string match !* $line]} {
                dict set out [string range $line 1 end] except
            } else {
                dict set out $line plain
            }
        }
        return $out
    }

    # True when `domain` is a public suffix, which takes no cookie.
    method IsPublicSuffix {domain} {
        if {[dict size $rules] == 0} {
            return [expr {[string first . $domain] < 0}]
        }
        if {[dict exists $rules $domain]} {
            return [expr {[dict get $rules $domain] ne "except"}]
        }
        set parent [join [lrange [split $domain .] 1 end] .]
        if {$parent ne {} && [dict exists $rules $parent] &&
                [dict get $rules $parent] eq "wild"} {
            return 1
        }
        return [expr {[string first . $domain] < 0}]
    }

    method policyAllow {operation domain path} {
        return 1
    }

    method storeCookie {options} {
        set now [clock seconds]
        set key [dict get $options key]
        set value [dict get $options value]
        set secure [expr {!![dict get $options secure]}]
        set domain [string tolower [dict get $options domain]]
        set origin [string tolower [dict get $options origin]]
        set path [dict get $options path]
        set hostonly [expr {!![dict get $options hostonly]}]
        catch {set domain [::tcl::idna encode $domain]}
        catch {set origin [::tcl::idna encode $origin]}
        if {[my IsPublicSuffix $domain]} {
            my Log warn "cookie $key on the public suffix $domain"
            return
        }
        if {$domain ne $origin && ![string match *.$domain $origin]} {
            my Log warn "cookie $key on $domain from $origin"
            return
        }
        if {[dict exists $options expires]} {
            set expires [dict get $options expires]
            set op [expr {$expires <= $now ? "delete" : "set"}]
        } else {
            set op session
        }
        if {![my policyAllow $op $domain $path]} {
            my Log info "policy rejects cookie $key on $domain"
            return
        }
        switch $op {
            delete {
                db eval {
                    DELETE FROM sessionCookies WHERE domain = $domain
                        AND path = $path AND key = $key AND originonly = $hostonly;
                    DELETE FROM persistentCookies WHERE domain = $domain
                        AND path = $path AND key = $key AND originonly = $hostonly;
                }
                incr deletions [db changes]
                my Vacuum
            }
            session {
                db eval {
                    DELETE FROM persistentCookies WHERE domain = $domain
                        AND path = $path AND key = $key AND originonly = $hostonly;
                    INSERT OR REPLACE INTO sessionCookies
                        (secure, domain, path, key, value, originonly, lastuse, creation)
                    VALUES ($secure, $domain, $path, $key, $value, $hostonly, $now, $now);
                }
            }
            set {
                db eval {
                    DELETE FROM sessionCookies WHERE domain = $domain
                        AND path = $path AND key = $key AND originonly = $hostonly;
                    INSERT OR REPLACE INTO persistentCookies
                        (secure, domain, path, key, value, originonly, expiry, lastuse, creation)
                    VALUES ($secure, $domain, $path, $key, $value, $hostonly, $expires, $now, $now);
                }
            }
        }
        return
    }

    # True when the path of a cookie covers the path of a request.
    method PathMatch {cookie request} {
        if {$cookie eq $request || $cookie eq "/"} {return 1}
        if {![string match $cookie* $request]} {return 0}
        return [expr {[string index $cookie end] eq "/" ||
            [string index $request [string length $cookie]] eq "/"}]
    }

    method Matching {domain hostonly secure path} {
        set out {}
        foreach table {sessionCookies persistentCookies} {
            db eval "SELECT key, value, path AS p, secure AS s FROM $table
                WHERE domain = :domain AND originonly = :hostonly ORDER BY id" {
                if {$s && !$secure} continue
                if {![my PathMatch $p $path]} continue
                lappend out $key $value
            }
        }
        return $out
    }

    method getCookies {proto host path} {
        set host [string tolower $host]
        catch {set host [::tcl::idna encode $host]}
        set secure [expr {$proto eq "https"}]
        set result {}
        # The cookies of the domains above the host, the widest first.
        set labels [split $host .]
        for {set i [expr {[llength $labels] - 1}]} {$i >= 1} {incr i -1} {
            set domain [join [lrange $labels $i end] .]
            if {[string first . $domain] < 0} continue
            lappend result {*}[my Matching $domain 0 $secure $path]
        }
        lappend result {*}[my Matching $host 1 $secure $path]
        return $result
    }

    method lookup {{host {}} {key {}}} {
        set n [llength [info level 0]]
        if {$n == 2} {
            return [db eval {
                SELECT DISTINCT domain FROM (
                    SELECT domain, id FROM sessionCookies
                    UNION ALL SELECT domain, id FROM persistentCookies)
            }]
        }
        if {$n == 3} {
            return [db eval {
                SELECT key FROM sessionCookies WHERE domain = $host
                UNION ALL SELECT key FROM persistentCookies WHERE domain = $host
            }]
        }
        set found [db eval {
            SELECT value FROM sessionCookies WHERE domain = $host AND key = $key
            UNION ALL SELECT value FROM persistentCookies
                WHERE domain = $host AND key = $key
        }]
        if {[llength $found] == 0} {
            return -code error "no such key for that host"
        }
        return [lindex $found 0]
    }

    # Deletes the expired persistent cookies, and the oldest past
    # -retain.
    method PurgeCookies {} {
        set now [clock seconds]
        db eval {DELETE FROM persistentCookies WHERE expiry <= $now}
        incr deletions [db changes]
        set retain [::http::cookiejar configure -retain]
        db eval {
            DELETE FROM persistentCookies WHERE id NOT IN (
                SELECT id FROM persistentCookies ORDER BY lastuse DESC LIMIT $retain)
        }
        incr deletions [db changes]
        my Vacuum
        my PostponePurge
        return
    }

    method Vacuum {} {
        if {$deletions >= [::http::cookiejar configure -vacuumtrigger]} {
            set deletions 0
            catch {db eval VACUUM}
        }
    }
}

package provide cookiejar 0.2.0
