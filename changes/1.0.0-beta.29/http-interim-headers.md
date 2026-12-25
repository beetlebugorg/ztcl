- **`http` drops the headers of a 1xx reply.** A `Content-Length`, a `Content-Encoding`, a `Transfer-Encoding`, or a charset of an interim reply such as 103 applied to the body of the real reply, which was then cut or an error.
<!-- area: Modules -->
