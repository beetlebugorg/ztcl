- **Keep an error after a charge that ends at 0 catchable.** A count of 0 no longer makes each error uncatchable: only a limit that failed does. A loop under `interp limit` that catches an error ended with that error in place of the error of the limit (#2454).
<!-- area: Core -->
