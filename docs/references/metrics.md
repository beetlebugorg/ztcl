# References of the metrics core

The metrics of `src/metrics/` follow the ideas of these sources. No code comes from them, and their source code was not read for this work.

| Source | What it gives |
|---|---|
| HdrHistogram by Gil Tene (hdrhistogram.org, public domain and BSD-2-Clause) | The histogram with equal parts in each power of 2, so that the relative error has a fixed bound over the full range. |
| The Prometheus data model (prometheus.io/docs/concepts) | The metric with a name and labels, one series for each set of label values, the kinds counter, gauge, and histogram, and the warning about labels with many values. |
| The OpenTelemetry metrics data model (opentelemetry.io/docs/specs/otel/metrics/data-model) | The unit and the help text of a metric, the histograms that add with no loss, the limit of series, and the overflow series. |
