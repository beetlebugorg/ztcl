# foobar: a library for ztcl. It uses no host access, sets no global
# variable, and exports its commands from the namespace foobar.
namespace eval foobar {
    namespace export greet
}
proc foobar::greet {who} {
    return "hello, $who"
}
package provide github.com/me/foobar 0.1.0
