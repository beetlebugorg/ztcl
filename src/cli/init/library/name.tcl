# {{name}}: a library for ztcl. It uses no host access, sets no global
# variable, and exports its commands from the namespace {{name}}.
namespace eval {{name}} {
    namespace export greet
}
proc {{name}}::greet {who} {
    return "hello, $who"
}
package provide {{path}} 0.1.0
