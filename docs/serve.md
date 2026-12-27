# Serve HTTP

`ztcl serve` is a small HTTP/1.1 server for one script. The script defines the proc `handle`, and the server calls it for each request.

```tcl
proc handle {req} {
    set name world
    if {[dict exists $req query name]} { set name [dict get $req query name] }
    return [dict create status 200 headers {content-type text/plain} body "hello $name\n"]
}
```

```sh
ztcl serve hello.tcl
curl 'http://127.0.0.1:8080/?name=Ann'
```

The server runs on Linux and macOS. It has no TLS. Put it behind a proxy with TLS before other machines reach it.

## The request

`handle` gets one dict:

| Key | Value |
|---|---|
| `method` | The method, such as `GET`. |
| `path` | The path before the `?`, as the client sent it, with its `%` escapes. |
| `query` | A dict of the decoded query. The last value of a key stays. |
| `headers` | A dict. Each name is in lower case. The values of one name join with `, `. |
| `body` | A byte array. |

## The response

The result of `handle` is a dict. Each key is optional.

| Key | Value |
|---|---|
| `status` | An integer from 200 to 599. The default is 200. |
| `headers` | A dict of names and values. |
| `body` | A byte array goes out as it is. Other text goes out as UTF-8. |

The server sets `content-length`, `connection`, and `date`. A script that gives `content-length`, `transfer-encoding`, `connection`, or `upgrade`, or a value with a line end, gets a 500.

After an error, a limit, or a wrong response, the client gets status 500 and the text `internal error`. The log has the cause.

## Each request is new

The interpreter resets before each request, also after an error. A variable, a proc, a channel, or an event of one request does not reach the next one. The script runs again for each request, so keep its top level short. State that must stay goes in a file or a database.

## Capabilities

A handler has no capability by default, also no `clock`. `--allow` turns on `clock`, `package`, `interp`, `random`, `env`, `event`, `file`, `channels`, `sqlite`, and `socket`. `file` and `channels` need `--root DIR`, the folder of the script.

A handler opens no connection until you give `--allow socket,channels`: `socket` connects, and `channels` has `gets`, `puts`, `read`, and `close` for the connection. Then `--net` says which addresses it reaches. The default, `loopback`, permits each service of the same machine. Never take the host or the port of a connection from the request: a stranger could then reach a database or an admin page through your server.

`--net any` permits each address in both directions. A handler with `socket` then also reaches your inner network and the metadata address of a cloud (169.254.169.254). Give two rules in place of it: `in:` for the clients, and the one service that the handler needs. The handler then connects to nothing else:

```sh
ztcl serve --listen 0.0.0.0:8080 --net allow=in:0.0.0.0/0,127.0.0.1:5432 \
    --root . --allow socket,channels hello.tcl
```

A handler that waits for a slow peer holds its worker for at most the time of `--time`. This holds for the lookup of a name, a connect, TLS, a read, and a write. The client then gets status 500, and the worker takes the next request. After a write that ended at the limit, the peer can still get its text.

`--allow env` shows the script the real environment of the server, with each key and password in it. Start the server with a small environment, or do not turn `env` on.

## Random numbers

`rand()` has the same seed at the start of each request, so each request gets the same numbers. `--seed` changes the seed, not this rule. Never make a token, a password, or a file name with `rand()`. Use `ztcl::crypto random`, which needs `--allow random`:

```tcl
package require ztcl::crypto
set token [binary encode hex [ztcl::crypto random 16]]
```

## Addresses

The server listens on `127.0.0.1:8080`. For another address, give `--listen` and a policy that permits it:

```sh
ztcl serve --listen 10.0.0.5:8080 --net allow=in:10.0.0.0/8 hello.tcl
ztcl serve --listen 0.0.0.0:8080 --net allow=in:0.0.0.0/0 hello.tcl
```

The policy also holds for each client. With the first line, only clients of `10.0.0.0/8` get an answer. The second line lets each machine that reaches the server use it.

A web page in a browser on the same machine can send requests to `127.0.0.1` too. So a handler that changes something checks the header `host`, or asks for a secret.

## Limits

| Limit | Default | Flag |
|---|---|---|
| Compute units of a request | 10,000,000 | `--compute` |
| Memory of the interpreter | 32 MiB | `--mem` |
| Run time of `handle` | 10 s | `--time` |
| Open files, pipes, and connections of a request | 64 | |
| Body of a request | 1 MiB | `--body` |
| Connections | 1,024 | `--max-conns` |
| Requests that run at one time | 1 | `--workers` |
| Request line, all headers | 8 KiB, 32 KiB | |
| Time for the headers, for the body | 10 s, 30 s | |
| Time of an idle connection | 5 s | |
| Requests of one connection | 100 | |
| Time to send a response | 30 s, and 8 s for each MiB | |
| Buffers of all connections | 256 MiB | |

At the run time limit the server stops the script. `after`, `vwait`, and a read or a write of a pipe end then too. A long native call does not stop. The server then closes the connection after 2 s more, and the worker is free when the call ends.

At the connection limit, a new client takes the place of the oldest idle or slow one: one that did not send its headers in 1 s, or that needs more than 5 s for its body or its response. A request that waits 10 s for a worker gets a 503.

## The log

The log goes to standard error, or to the file of `--log`. Each request has one line with tabs between the fields: the time, the address of the client, the method, the path, the status, the compute units, the bytes of the body, the milliseconds, and the reason. The path has no query. The lines of `puts` follow with `  | `, and the cause of a failure with `  ! `. The log has no headers and no body of a request, but an error message of your script can have a part of them.

When a handler fails, the log shows the commands that the handler ran. Do not evaluate a list with the headers in it, such as `uplevel #0 [list sub $headers]`: when that call fails, its first 150 characters stand in the log, and a password can be in them.

## The end

SIGTERM and SIGINT end the server. It takes no new connection, lets each complete request finish, and exits with 0. A second signal ends it at once.
