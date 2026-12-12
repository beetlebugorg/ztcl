//! Three commands of Tcl in Rust (docs/project-commands.md).

/// rust::greet NAME
fn greet(args: &[&str]) -> Result<String, String> {
    match args {
        [name] => Ok(format!("hello {name}")),
        _ => Err("wrong # args: should be \"greet name\"".into()),
    }
}

/// rust::add INT ...
fn add(args: &[&str]) -> Result<i64, String> {
    args.iter()
        .map(|a| a.parse::<i64>().map_err(|_| format!("expected integer but got \"{a}\"")))
        .sum()
}

/// rust::twice TEXT: calls back into Tcl.
fn twice(args: &[&str]) -> Result<String, String> {
    ztcl::eval(&format!("string repeat {{{}}} 2", args.join(" ")))
}

ztcl::commands!(greet, add, twice);
