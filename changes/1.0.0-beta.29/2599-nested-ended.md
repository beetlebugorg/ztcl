<!-- area: Speed -->
- **Nested objects that end while they run** (#2599): the time grows with the count of the objects, not with its cube. A method that destroys its object and then calls a method of a new object, 400 deep, took 551 ms and takes 13 ms. Each ended namespace keeps the frame that holds it, so a return checks only the namespaces that it can free.
