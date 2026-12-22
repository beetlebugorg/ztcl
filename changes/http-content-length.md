- **`http` refuses a reply with a bad `Content-Length`.** The value must have digits only, and two values must be equal. Before, the last one won, a value such as `0x10` counted as 16, and `-1` read to the end of the data. The request now ends with the error `bad Content-Length in the reply`.
<!-- area: Modules -->
