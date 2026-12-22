# The host of a cloud task

`src/cloud/aws_boot.zig` makes the user data of an AWS host that runs one
task. The text is in, the text is out: the module starts no host and has no
command. The template is `src/cloud/aws_boot.txt`. The host is Amazon Linux
2023 with cloud-init, systemd, curl, and tar.

## The host

- A boot hook sets a systemd timer that powers the host off at its end of
  life. A shutdown that waits for a unit does not stop the timer. When `systemd-run` fails, a `sleep` does it. The host then
  terminates when the launch sets
  `InstanceInitiatedShutdownBehavior=terminate`.
- The script makes the user `ztcl` and starts a watch of the Spot notice. The
  watch asks the metadata service (IMDSv2) each 5 seconds.
- It gets the input archive into `/work`, from a presigned URL or from the
  user data.
- It runs the task as `ztcl`, or as root, in `/work` with `OUT=/out`. The
  task is in a systemd scope. When the shell of the task ends, the script
  ends each process of the scope. A process that root moves out of the
  scope ends with the host. The output of the task goes to a
  file, so a process that stays cannot hold the script.
- The task has a time limit: the rest of the life of the host less 120
  seconds, or less a quarter of the rest when that is below 480 seconds. At
  the limit the task gets a TERM, and a KILL 5 seconds later. The exit code
  is then 124 or 137, and the script sends the result as for each task.
- Each line of the output of the task goes to the console with the prefix
  `ztcl| `, until 10 seconds after the end of the task. The log has all of
  them. The events go to the console as `ztcl-event KIND ARGS`,
  each on a line of its own after an empty line or the end of a line:
  `state input`, `state task`, `exit CODE`, `state partial`, `state done`, `error input`,
  `error output`, and `spot-notice JSON`.
- With an output URL, it puts `/out` and `meta/` in a pax archive and sends
  it. `meta/` has the exit code (`exit`) and the output (`log`).
- With no space for the archive, the script sends `meta/` alone, from memory:
  `exit`, the last 1 MiB of `log`, and `partial`. It then writes the event
  `state partial`. The script removes `/work` and the input before it makes
  the archive.
- Then it powers off with `systemctl poweroff --force --force`, which waits
  for no unit.

## The rules of the text

- The user data has at most 16,384 bytes. More is `error.TooLarge`.
- The life of a host is 1 second to 24 hours: `expires` less `now`, in Unix
  seconds. Another life, such as one from a time in milliseconds, is
  `error.BadLife`. The boot hook has the life too, so a host with a wrong
  clock does not run longer.
- A task with a NUL byte is `error.BadTask`.
- A URL starts with `https://` and has only the characters of a URL with no
  `'`. Another URL is `error.BadUrl`.
- The input is a URL or bytes. Both are `error.Both`.
- The task goes in a here document whose end line has 16 random digits. A
  task that has that line, or the line between two MIME parts, gives
  `error.Collision`. The caller makes new digits and tries again.
- The MIME parts are `us-ascii`. A task with a byte above 0x7F is one line
  that evaluates the base64 form of the task.
- The user data has no credentials. Its secrets are the presigned URLs,
  and the caller makes them end with the life of the host.
