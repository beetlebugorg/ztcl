# {{name}}::greet

Gives a greeting for a name.

```tcl
{{name}}::greet WHO
```

| Argument | Meaning |
|---|---|
| `WHO` | The name to greet. |

The result is the text `hello, WHO`.

```tcl
package require {{path}}
{{name}}::greet you
```
