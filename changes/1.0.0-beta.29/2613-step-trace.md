<!-- area: Fixes -->
- **A step trace goes off when the memory of the script ends at the start of the traced call** (#2613). Its hook could stay in the list, so the trace ran for each later command.
