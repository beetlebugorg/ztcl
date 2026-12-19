- **The new module `ztcl::ai` is a client of the Messages API of Claude** (#2531): `ztcl::ai send` gives the text of the reply, and `ztcl::ai stream` calls a command with each piece of text as it comes. `ztcl::ai models` gives the ids of the models of the key. The key goes only into the header of the request.
<!-- area: Modules -->
